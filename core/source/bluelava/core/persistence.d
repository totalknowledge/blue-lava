// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.persistence;

public import bluelava.core.persistence_model;
public import bluelava.core.persistence_migration : applyMigrationOperation, PersistenceSaveMigrationFn;
public import bluelava.core.persistence_storage;
public import bluelava.core.persistence_participant;
public import bluelava.core.persistence_core_participants;

import bluelava.core.configuration : ConfigurationManager;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainLifecycleState;
import bluelava.core.manifest : ConfigurationScope, ConfigurationSettingPolicy,
    environmentMatchesList, GameManifest;
import bluelava.core.module_descriptors : EngineModule, ModuleDescriptor,
    ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.persistence_migration : convertNumber, dropUnusedResources;
import bluelava.core.resource : ResourceId, ResourceProvider;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, TypeDescriptor,
    validIdentifier;
import bluelava.sulfur.native;
import core.sync.mutex : Mutex;
import core.thread : thread_attachThis, thread_detachThis;
import std.algorithm.sorting : sort;
import std.conv : to;
import std.datetime.systime : Clock;

enum uint currentPersistenceSchemaVersion = 1;

enum string persistenceAutosaveEnabledSetting = "persistence.autosave.enabled";
enum string persistenceAutosaveIntervalSetting = "persistence.autosave.intervalSeconds";
enum string persistenceAutosaveMaxCountSetting = "persistence.autosave.maxCount";
enum string persistenceShutdownSaveSetting = "persistence.shutdown.save";

/// Registers standard engine-default persistence configuration settings.
public void registerPersistenceSettings(ConfigurationManager configuration)
{
    if (configuration is null)
    {
        return;
    }

    ConfigurationSettingPolicy enabledPolicy;
    enabledPolicy.identifier = persistenceAutosaveEnabledSetting;
    enabledPolicy.displayName = "Enable Automatic Persistence";
    enabledPolicy.description = "Enables periodic automatic persistence triggers.";
    enabledPolicy.valueKind = PropertyValueKind.boolean;
    enabledPolicy.hasDefault = true;
    enabledPolicy.defaultValue = propBool(true);
    enabledPolicy.overridableScopes = [
        ConfigurationScope.gameDeveloper,
        ConfigurationScope.officialContent,
        ConfigurationScope.userPreferences,
        ConfigurationScope.deployment,
        ConfigurationScope.runtimeState,
    ];
    cast(void) configuration.registerEngineDefault(enabledPolicy);

    ConfigurationSettingPolicy intervalPolicy;
    intervalPolicy.identifier = persistenceAutosaveIntervalSetting;
    intervalPolicy.displayName = "Automatic Persistence Interval";
    intervalPolicy.description = "Override interval in seconds for periodic autosaves (0 uses policy default).";
    intervalPolicy.valueKind = PropertyValueKind.floatingPoint;
    intervalPolicy.hasDefault = true;
    intervalPolicy.defaultValue = propFloat(0.0);
    intervalPolicy.hasMinimum = true;
    intervalPolicy.minimum = 0.0;
    intervalPolicy.overridableScopes = [
        ConfigurationScope.gameDeveloper,
        ConfigurationScope.officialContent,
        ConfigurationScope.userPreferences,
        ConfigurationScope.deployment,
        ConfigurationScope.runtimeState,
    ];
    cast(void) configuration.registerEngineDefault(intervalPolicy);

    ConfigurationSettingPolicy maxCountPolicy;
    maxCountPolicy.identifier = persistenceAutosaveMaxCountSetting;
    maxCountPolicy.displayName = "Maximum Retained Autosaves";
    maxCountPolicy.description = "Override retention limit for autosaves (0 uses policy default).";
    maxCountPolicy.valueKind = PropertyValueKind.unsignedInteger;
    maxCountPolicy.hasDefault = true;
    maxCountPolicy.defaultValue = propUint(0);
    maxCountPolicy.overridableScopes = [
        ConfigurationScope.gameDeveloper,
        ConfigurationScope.officialContent,
        ConfigurationScope.userPreferences,
        ConfigurationScope.deployment,
        ConfigurationScope.runtimeState,
    ];
    cast(void) configuration.registerEngineDefault(maxCountPolicy);

    ConfigurationSettingPolicy shutdownPolicy;
    shutdownPolicy.identifier = persistenceShutdownSaveSetting;
    shutdownPolicy.displayName = "Save on Shutdown";
    shutdownPolicy.description = "Controls whether lifecycleShutdown persistence triggers run on clean exit.";
    shutdownPolicy.valueKind = PropertyValueKind.boolean;
    shutdownPolicy.hasDefault = true;
    shutdownPolicy.defaultValue = propBool(true);
    shutdownPolicy.overridableScopes = [
        ConfigurationScope.gameDeveloper,
        ConfigurationScope.officialContent,
        ConfigurationScope.userPreferences,
        ConfigurationScope.deployment,
        ConfigurationScope.runtimeState,
    ];
    cast(void) configuration.registerEngineDefault(shutdownPolicy);
}

private struct RegisteredProvider
{
    PersistenceStorageProvider provider;
    PersistenceAuthority maxAuthority;
    bool ownedByManager;
    bool closed;
}

private struct ActiveScopeState
{
    string scopeIdentifier;
    string instanceKey;
    ulong lastSequence = 0;
    ulong periodicElapsedNanoseconds = 0;
    ulong autosaveCounter = 0;
}

private final class AsyncWriteTask
{
    PersistenceManager manager;
    PersistenceStorageProvider provider;
    Mutex scopeMutex;
    PersistenceSnapshot snapshot;
    bool incremental;
    /// The save adds these changes to the stored one, whether or not `incremental` writes them alone.
    bool partial;
    PersistenceSnapshot changes;
    string scopeIdentifier;
    string instanceKey;
    string saveIdentifier;
    string category;
    uint retentionLimit;
    PersistenceResult result;
    sulfur_scheduler_native_job* nativeJob;
    bool finished;
}

/// Saved state that has been read, migrated and validated in memory. `PersistenceManager.restorePrepared`
/// applies it. Until then neither the running game nor the stored save has changed.
final class PreparedRestore
{
    private PersistenceScopeDefinition scopeDef;
    private PersistencePolicy policy;
    private PersistenceStorageProvider provider;
    private PersistenceParticipant[] ordered;
    private PersistenceSnapshot snapshot;
    private string instanceKey;
    private uint savedVersion;
    private bool missing;
    private bool migrated;

    /// There is no such save, and the scope's missing policy lets the game go on without one.
    bool isMissing() const { return missing; }

    /// The stored save is of an older version than the state that is ready to be restored.
    bool isMigrated() const { return migrated; }

    /// The game's save version that the stored save has.
    uint storedSaveVersion() const { return savedVersion; }

    PersistenceRecordMetadata metadata() const { return cloneMetadata(snapshot.metadata); }
}

/// Entries and deletions of incremental writes that failed, so the next write includes them.
private struct UndeliveredChanges
{
    PersistenceEntry[string] entries;
    bool[string] deletedKeys;
}

extern(C) private sulfur_status executeAsyncPersistenceJob(
    const(sulfur_scheduler_native_job)* job, void* userData)
{
    bool attached = false;
    try
    {
        import core.thread : Thread;
        if (Thread.getThis() is null)
        {
            thread_attachThis();
            attached = true;
        }
        auto task = cast(AsyncWriteTask) userData;
        if (task is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (job !is null && sulfur_scheduler_native_job_cancelled(cast(sulfur_scheduler_native_job*) job))
        {
            task.result.status = PersistenceStatus.cancelled;
            task.result.error = "Asynchronous persistence write cancelled";
            task.manager.finishAsyncWriteTask(task);
            return SULFUR_STATUS_SUCCESS;
        }
        task.manager.runAsyncWriteTask(task);
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Throwable)
    {
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
    finally
    {
        if (attached)
        {
            thread_detachThis();
        }
    }
}

extern(C) private sulfur_status persistenceTickHook(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    (cast(void) runtime);
    try
    {
        auto manager = cast(PersistenceManager) user;
        if (manager !is null && frame !is null)
        {
            manager.onRuntimeTick(frame.delta_ns);
        }
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception)
    {
        return SULFUR_STATUS_SUCCESS;
    }
}

/// Core persistence coordinator owned by `EngineContext`.
/// Enforces scope, policy, authority, security, consistency, migration, and restoration order.
final class PersistenceManager
{
    private EngineContext engine;
    private RegisteredProvider[string] providers;
    private PersistenceScopeDefinition[string] scopes;
    private string[] scopeOrder;
    private PersistencePolicy[string] policies;
    private string[] policyOrder;
    private ActiveScopeState[string] activeScopeMap;
    private string[] activeScopeOrder;
    private PersistenceParticipant[string] registeredParticipants;
    private string[] participantOrder;
    private PersistenceMigrationHandler[] migrations;
    /// 0 while the game does not version its saves.
    private uint declaredSaveVersion;
    private PersistenceSaveMigration[] saveMigrations;
    private PersistenceSaveMigrationFn[uint] codeMigrations;
    /// Slots whose stored save is known to have the current version, or not to exist.
    private bool[string] currentSlots;
    /// Slots whose stored save could not be restored. Automatic saves leave them alone.
    private bool[string] unreadableSlots;
    private UndeliveredChanges[string] undelivered;
    private PersistedContentDependency[] installedContentDependencies;
    private string[] installedPackageOrder;

    private CoreDomainPersistenceParticipant domainParticipant;
    private CoreEntityPersistenceParticipant entityParticipant;
    private CoreComponentPersistenceParticipant componentParticipant;
    private CoreRelationshipPersistenceParticipant relationshipParticipant;
    private CoreSystemPersistenceParticipant systemParticipant;
    private GameDataPersistenceParticipant gameDataParticipant;

    private Mutex stateMutex;
    private Mutex[string] scopeWriteMutexes;
    private AsyncWriteTask[] activeAsyncTasks;
    private AsyncWriteTask[] completedAsyncTasks;
    private size_t pendingAsyncCount;
    private PersistenceStatus[string] lastScopeStatus;
    private string[string] lastScopeError;
    private bool[string] restoredDomainSet;
    private bool localAuthorityEnabled = false;
    private bool runtimeHookInstalled = false;
    private sulfur_runtime_hook runtimeHook;
    private bool destroyed = false;

    this(EngineContext owningContext)
    {
        engine = owningContext;
        stateMutex = new Mutex();

        domainParticipant = new CoreDomainPersistenceParticipant();
        entityParticipant = new CoreEntityPersistenceParticipant();
        componentParticipant = new CoreComponentPersistenceParticipant();
        relationshipParticipant = new CoreRelationshipPersistenceParticipant();
        systemParticipant = new CoreSystemPersistenceParticipant();
        gameDataParticipant = new GameDataPersistenceParticipant();

        registerParticipant(domainParticipant);
        registerParticipant(entityParticipant);
        registerParticipant(componentParticipant);
        registerParticipant(relationshipParticipant);
        registerParticipant(systemParticipant);
        registerParticipant(gameDataParticipant);
    }

    package void installRuntimeHook()
    {
        if (runtimeHookInstalled || engine is null || engine.isDestroyed())
        {
            return;
        }
        if (engine.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, -10, &persistenceTickHook,
                cast(void*) this, &runtimeHook) == SULFUR_STATUS_SUCCESS)
        {
            runtimeHookInstalled = true;
        }
    }

    /// Configures whether local authoritative persistence is enabled (e.g. single-player Player).
    /// Server execution always has authoritative permission regardless of this flag.
    void setLocalAuthority(bool enabled)
    {
        localAuthorityEnabled = enabled;
    }

    bool hasLocalAuthority()
    {
        if (engine !is null &&
            engine.modules().actualExecutionEnvironment() == ModuleExecutionEnvironment.server)
        {
            return true;
        }
        return localAuthorityEnabled;
    }

    bool isDomainRestored(string domainIdentifier) const
    {
        return (domainIdentifier in restoredDomainSet) !is null;
    }

    void clearRestoredDomainMarkers()
    {
        restoredDomainSet.clear();
    }

    /// Clears persisted in-memory game-data entries for a single scope (e.g. on gameplay session reset).
    void clearScopeGameData(string scopeIdentifier)
    {
        if (gameDataParticipant !is null && scopeIdentifier.length != 0)
        {
            gameDataParticipant.clearScope(scopeIdentifier);
        }
    }

    /// Clears domain-associated persistence metadata for a destroyed or reset domain.
    void clearDomainMetadata(string domainIdentifier)
    {
        if (domainIdentifier.length == 0) return;
        restoredDomainSet.remove(domainIdentifier);
        if (domainParticipant !is null)
        {
            domainParticipant.clearDomainData(domainIdentifier);
        }
    }

    /// Registers active expansion/mod content versions for compatibility verification.
    void setContentDependencies(const PersistedContentDependency[] dependencies)
    {
        installedContentDependencies = dependencies.dup;
    }

    /// Alias for setting installed game, expansion, and mod content dependencies.
    void setInstalledContentDependencies(const PersistedContentDependency[] dependencies)
    {
        setContentDependencies(dependencies);
    }

    const(PersistedContentDependency)[] contentDependencies() const
    {
        return installedContentDependencies;
    }

    /// Records the validated active package activation order stamped into saves.
    void setInstalledPackageActivationOrder(const string[] activationOrder)
    {
        installedPackageOrder = activationOrder.dup;
    }

    const(string)[] packageActivationOrder() const
    {
        return installedPackageOrder;
    }

    /// Registers a host-authorized storage destination provider.
    PersistenceStatus registerStorageProvider(string destinationIdentifier,
        PersistenceStorageProvider provider,
        PersistenceAuthority maxAuthority = PersistenceAuthority.authoritativeServer,
        bool takeOwnership = true)
    {
        if (destroyed) return PersistenceStatus.contextDestroyed;
        if (!validIdentifier(destinationIdentifier) || provider is null)
        {
            return PersistenceStatus.invalidConfiguration;
        }
        if ((destinationIdentifier in providers) !is null)
        {
            return PersistenceStatus.duplicateProvider;
        }
        if (!provider.isOpen())
        {
            string openError;
            PersistenceStatus st = provider.open(openError);
            if (st != PersistenceStatus.success)
            {
                return st;
            }
        }
        providers[destinationIdentifier] = RegisteredProvider(provider, maxAuthority, takeOwnership, false);
        currentSlots.clear();
        return PersistenceStatus.success;
    }

    /// Completes pending async writes, performs a checked close on the named provider if open,
    /// and unregisters it. Propagates any pending-write or checked-close failure.
    PersistenceStatus closeStorageProvider(string destinationIdentifier, out string error)
    {
        error = null;
        auto found = destinationIdentifier in providers;
        if (found is null)
        {
            error = "Persistence storage provider '" ~ destinationIdentifier ~ "' is not registered";
            return PersistenceStatus.providerNotFound;
        }

        string asyncErr;
        PersistenceStatus asyncSt = waitPendingAsyncChecked(asyncErr);
        PersistenceStatus closeSt = PersistenceStatus.success;
        string closeErr;
        if (found.provider !is null && !found.closed)
        {
            found.closed = true;
            closeSt = found.provider.close(closeErr);
            if (found.ownedByManager)
            {
                found.provider.destroy();
            }
        }
        providers.remove(destinationIdentifier);
        if (asyncSt != PersistenceStatus.success)
        {
            error = asyncErr;
            return asyncSt;
        }
        if (closeSt != PersistenceStatus.success)
        {
            error = closeErr.length != 0 ? closeErr
                : "Checked close failed for persistence provider '" ~ destinationIdentifier ~ "'";
            return closeSt;
        }
        return PersistenceStatus.success;
    }

    /// Completes all pending async writes and performs a checked close on every manager-owned
    /// storage provider. All owned providers are closed even if one reports an error; the first
    /// pending-write or checked-close failure is returned so callers can handle it explicitly.
    PersistenceStatus closeOwnedProviders(out string error)
    {
        error = null;
        string firstError;
        PersistenceStatus firstStatus = waitPendingAsyncChecked(firstError);

        foreach (id, ref reg; providers)
        {
            if (!reg.ownedByManager || reg.provider is null || reg.closed)
            {
                continue;
            }
            reg.closed = true;
            string closeErr;
            PersistenceStatus closeSt = reg.provider.close(closeErr);
            reg.provider.destroy();
            if (closeSt != PersistenceStatus.success && firstStatus == PersistenceStatus.success)
            {
                firstStatus = closeSt;
                firstError = closeErr.length != 0
                    ? closeErr
                    : "Checked close failed for persistence provider '" ~ id ~ "'";
            }
        }
        error = firstError;
        return firstStatus;
    }

    PersistenceStatus unregisterStorageProvider(string destinationIdentifier)
    {
        auto found = destinationIdentifier in providers;
        if (found is null)
        {
            return PersistenceStatus.providerNotFound;
        }
        if (found.ownedByManager && found.provider !is null)
        {
            if (!found.closed)
            {
                string ignored;
                cast(void) found.provider.close(ignored);
                found.closed = true;
            }
            found.provider.destroy();
        }
        providers.remove(destinationIdentifier);
        return PersistenceStatus.success;
    }

    PersistenceStorageProvider storageProvider(string destinationIdentifier)
    {
        auto found = destinationIdentifier in providers;
        return found is null ? null : found.provider;
    }

    /// Registers a named persistence scope.
    PersistenceStatus registerScope(PersistenceScopeDefinition scopeDef, out string error)
    {
        if (destroyed)
        {
            error = "Engine context is destroyed";
            return PersistenceStatus.contextDestroyed;
        }
        if (!validateScopeDefinition(scopeDef, error))
        {
            return PersistenceStatus.invalidScope;
        }
        if ((scopeDef.identifier in scopes) !is null)
        {
            error = "Duplicate persistence scope '" ~ scopeDef.identifier ~ "'";
            return PersistenceStatus.duplicateScope;
        }
        scopes[scopeDef.identifier] = scopeDef;
        scopeOrder ~= scopeDef.identifier;
        scopeWriteMutexes[scopeDef.identifier] = new Mutex();
        error = null;
        return PersistenceStatus.success;
    }

    PersistenceStatus registerScope(PersistenceScopeDefinition scopeDef)
    {
        string ignored;
        return registerScope(scopeDef, ignored);
    }

    bool lookupScope(string scopeIdentifier, out PersistenceScopeDefinition scopeDef) const
    {
        auto found = scopeIdentifier in scopes;
        if (found is null) return false;
        scopeDef = cloneScopeDefinition(*found);
        return true;
    }

    PersistenceScopeDefinition[] enumerateScopes() const
    {
        PersistenceScopeDefinition[] list;
        foreach (id; scopeOrder)
        {
            if (auto found = id in scopes)
            {
                list ~= cloneScopeDefinition(*found);
            }
        }
        return list;
    }

    /// Activates a registered scope for the current execution environment and optional instance key.
    PersistenceStatus activateScope(string scopeIdentifier, string instanceKey = "")
    {
        if (destroyed) return PersistenceStatus.contextDestroyed;
        auto found = scopeIdentifier in scopes;
        if (found is null) return PersistenceStatus.scopeNotFound;

        auto env = currentEnvironment();
        if (!environmentMatchesList(found.allowedEnvironments, env))
        {
            return PersistenceStatus.environmentMismatch;
        }

        string effectiveInstance = instanceKey.length != 0 ? instanceKey : found.instanceKey;
        if (auto existing = scopeIdentifier in activeScopeMap)
        {
            existing.instanceKey = effectiveInstance;
            return PersistenceStatus.success;
        }
        activeScopeMap[scopeIdentifier] = ActiveScopeState(scopeIdentifier, effectiveInstance, 0, 0, 0);
        activeScopeOrder ~= scopeIdentifier;
        return PersistenceStatus.success;
    }

    PersistenceStatus deactivateScope(string scopeIdentifier)
    {
        if ((scopeIdentifier in activeScopeMap) is null)
        {
            return PersistenceStatus.scopeNotFound;
        }
        activeScopeMap.remove(scopeIdentifier);
        foreach (i, id; activeScopeOrder)
        {
            if (id == scopeIdentifier)
            {
                activeScopeOrder = activeScopeOrder[0 .. i] ~ activeScopeOrder[i + 1 .. $];
                break;
            }
        }
        return PersistenceStatus.success;
    }

    bool isScopeActive(string scopeIdentifier) const
    {
        return (scopeIdentifier in activeScopeMap) !is null;
    }

    string[] activeScopes() const
    {
        return activeScopeOrder.dup;
    }

    /// Registers a declarative persistence policy.
    PersistenceStatus registerPolicy(PersistencePolicy policy, out string error)
    {
        if (destroyed)
        {
            error = "Engine context is destroyed";
            return PersistenceStatus.contextDestroyed;
        }
        if (!validatePersistencePolicy(policy, error))
        {
            return PersistenceStatus.invalidPolicy;
        }
        if ((policy.identifier in policies) !is null)
        {
            error = "Duplicate persistence policy '" ~ policy.identifier ~ "'";
            return PersistenceStatus.duplicatePolicy;
        }
        policies[policy.identifier] = policy;
        policyOrder ~= policy.identifier;
        error = null;
        return PersistenceStatus.success;
    }

    PersistenceStatus registerPolicy(PersistencePolicy policy)
    {
        string ignored;
        return registerPolicy(policy, ignored);
    }

    bool lookupPolicy(string policyIdentifier, out PersistencePolicy policy) const
    {
        auto found = policyIdentifier in policies;
        if (found is null) return false;
        policy = clonePolicy(*found);
        return true;
    }

    PersistencePolicy[] enumeratePolicies() const
    {
        PersistencePolicy[] list;
        foreach (id; policyOrder)
        {
            if (auto found = id in policies)
            {
                list ~= clonePolicy(*found);
            }
        }
        return list;
    }

    /// Applies manifest-declared scopes, policies, and default active scopes.
    PersistenceStatus applyManifestConfig(const PersistenceManifestConfig config, out string error)
    {
        if (destroyed)
        {
            error = "Engine context is destroyed";
            return PersistenceStatus.contextDestroyed;
        }
        if (!validatePersistenceManifestConfig(config, error))
        {
            return PersistenceStatus.invalidConfiguration;
        }
        foreach (ref policy; config.policies)
        {
            if ((policy.identifier in policies) is null)
            {
                PersistenceStatus st = registerPolicy(clonePolicy(policy), error);
                if (st != PersistenceStatus.success) return st;
            }
        }
        foreach (ref scopeDef; config.scopes)
        {
            if ((scopeDef.identifier in scopes) is null)
            {
                PersistenceStatus st = registerScope(cloneScopeDefinition(scopeDef), error);
                if (st != PersistenceStatus.success) return st;
            }
        }
        if (config.saveVersion != 0)
        {
            declaredSaveVersion = config.saveVersion;
            saveMigrations = null;
            foreach (ref step; config.migrations)
            {
                saveMigrations ~= cloneSaveMigration(step);
            }
            currentSlots.clear();
        }
        foreach (scopeId; config.defaultActiveScopes)
        {
            auto sc = scopeId in scopes;
            if (sc !is null && environmentMatchesList(sc.allowedEnvironments, currentEnvironment()))
            {
                cast(void) activateScope(scopeId, sc.instanceKey);
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    /// Registers an explicit persistence participant (Core, game-specific, or custom system).
    PersistenceStatus registerParticipant(PersistenceParticipant participant)
    {
        if (destroyed) return PersistenceStatus.contextDestroyed;
        if (participant is null || !validIdentifier(participant.participantIdentifier()))
        {
            return PersistenceStatus.invalidConfiguration;
        }
        string id = participant.participantIdentifier();
        if ((id in registeredParticipants) !is null)
        {
            return PersistenceStatus.duplicateParticipant;
        }
        registeredParticipants[id] = participant;
        participantOrder ~= id;
        return PersistenceStatus.success;
    }

    PersistenceStatus unregisterParticipant(string participantIdentifier)
    {
        if ((participantIdentifier in registeredParticipants) is null)
        {
            return PersistenceStatus.participantNotFound;
        }
        registeredParticipants[participantIdentifier].releasePersistenceResources();
        registeredParticipants.remove(participantIdentifier);
        foreach (i, id; participantOrder)
        {
            if (id == participantIdentifier)
            {
                participantOrder = participantOrder[0 .. i] ~ participantOrder[i + 1 .. $];
                break;
            }
        }
        return PersistenceStatus.success;
    }

    /// The version written into new saves. Saves of games that declare none are version 1.
    uint saveVersion() const
    {
        return declaredSaveVersion == 0 ? 1 : declaredSaveVersion;
    }

    /// Registers the part of the game's migration from save version `fromVersion` to the next that needs
    /// code. It changes a copy of the saved state, which is discarded when it returns false or throws.
    PersistenceStatus registerSaveMigration(uint fromVersion, PersistenceSaveMigrationFn migrate)
    {
        if (fromVersion == 0 || migrate is null || (fromVersion in codeMigrations) !is null)
        {
            return PersistenceStatus.invalidConfiguration;
        }
        codeMigrations[fromVersion] = migrate;
        return PersistenceStatus.success;
    }

    /// Registers a schema migration handler for a participant or a component type.
    void registerMigration(PersistenceMigrationHandler handler)
    {
        if (handler.participantIdentifier.length != 0 && handler.migrate !is null)
        {
            migrations ~= handler;
        }
    }

    // --- Explicitly registered game, domain, system, and script data ---

    void setDomainData(string domainIdentifier, string key, PropertyValue value)
    {
        domainParticipant.setDomainData(domainIdentifier, key, value);
    }

    bool getDomainData(string domainIdentifier, string key, out PropertyValue value) const
    {
        return domainParticipant.getDomainData(domainIdentifier, key, value);
    }

    bool deleteDomainData(string domainIdentifier, string key)
    {
        return domainParticipant.deleteDomainData(domainIdentifier, key);
    }

    void setSystemData(string domainIdentifier, string systemIdentifier, string key, PropertyValue value)
    {
        systemParticipant.setSystemData(domainIdentifier, systemIdentifier, key, value);
    }

    bool getSystemData(string domainIdentifier, string systemIdentifier, string key, out PropertyValue value) const
    {
        return systemParticipant.getSystemData(domainIdentifier, systemIdentifier, key, value);
    }

    bool deleteSystemData(string domainIdentifier, string systemIdentifier, string key)
    {
        return systemParticipant.deleteSystemData(domainIdentifier, systemIdentifier, key);
    }

    PersistenceStatus setGameData(string scopeIdentifier, string key, PropertyValue value)
    {
        if (destroyed) return PersistenceStatus.contextDestroyed;
        auto sc = scopeIdentifier in scopes;
        if (sc is null) return PersistenceStatus.scopeNotFound;
        string authErr;
        PersistenceStatus auth = checkWriteAuthority(*sc, authErr);
        if (auth != PersistenceStatus.success) return auth;
        if (!validIdentifier(key)) return PersistenceStatus.invalidConfiguration;
        gameDataParticipant.setValue(scopeIdentifier, key, value);
        return PersistenceStatus.success;
    }

    bool getGameData(string scopeIdentifier, string key, out PropertyValue value) const
    {
        return gameDataParticipant.getValue(scopeIdentifier, key, value);
    }

    PersistenceStatus deleteGameData(string scopeIdentifier, string key)
    {
        if (destroyed) return PersistenceStatus.contextDestroyed;
        auto sc = scopeIdentifier in scopes;
        if (sc is null) return PersistenceStatus.scopeNotFound;
        string authErr;
        PersistenceStatus auth = checkWriteAuthority(*sc, authErr);
        if (auth != PersistenceStatus.success) return auth;
        return gameDataParticipant.deleteValue(scopeIdentifier, key)
            ? PersistenceStatus.success
            : PersistenceStatus.notFound;
    }

    string[] listGameDataKeys(string scopeIdentifier) const
    {
        return gameDataParticipant.keys(scopeIdentifier);
    }

    /// Stores data for one participant, keyed by the principal it acts as so the data outlives
    /// connections and follows the player across reconnections and restores. Only server-owned
    /// scopes (`PersistenceAuthority.authoritativeServer`) hold participant data, and writing needs
    /// local authority like any other authoritative write, so a client cannot change it.
    PersistenceStatus setParticipantData(string scopeIdentifier, string principal, string key,
        PropertyValue value)
    {
        PersistenceStatus checked = checkParticipantData(scopeIdentifier, principal, key);
        if (checked != PersistenceStatus.success)
        {
            return checked;
        }
        return setGameData(scopeIdentifier, participantDataKey(principal, key), value);
    }

    bool getParticipantData(string scopeIdentifier, string principal, string key,
        out PropertyValue value) const
    {
        if (!validIdentifier(principal) || !validIdentifier(key))
        {
            return false;
        }
        return getGameData(scopeIdentifier, participantDataKey(principal, key), value);
    }

    PersistenceStatus deleteParticipantData(string scopeIdentifier, string principal, string key)
    {
        PersistenceStatus checked = checkParticipantData(scopeIdentifier, principal, key);
        if (checked != PersistenceStatus.success)
        {
            return checked;
        }
        return deleteGameData(scopeIdentifier, participantDataKey(principal, key));
    }

    private PersistenceStatus checkParticipantData(string scopeIdentifier, string principal, string key) const
    {
        if (destroyed)
        {
            return PersistenceStatus.contextDestroyed;
        }
        const(PersistenceScopeDefinition)* definition = scopeIdentifier in scopes;
        if (definition is null)
        {
            return PersistenceStatus.scopeNotFound;
        }
        if (definition.authority != PersistenceAuthority.authoritativeServer ||
            !validIdentifier(principal) || !validIdentifier(key))
        {
            return PersistenceStatus.invalidConfiguration;
        }
        return PersistenceStatus.success;
    }

    private static string participantDataKey(string principal, string key)
    {
        return "participant." ~ principal ~ "." ~ key;
    }

    PersistenceStatus setScriptData(string scopeIdentifier, string scriptIdentifier,
        string key, PropertyValue value)
    {
        if (!validIdentifier(scriptIdentifier) || !validIdentifier(key))
        {
            return PersistenceStatus.invalidConfiguration;
        }
        return setGameData(scopeIdentifier, "script." ~ scriptIdentifier ~ "." ~ key, value);
    }

    bool getScriptData(string scopeIdentifier, string scriptIdentifier,
        string key, out PropertyValue value) const
    {
        return getGameData(scopeIdentifier, "script." ~ scriptIdentifier ~ "." ~ key, value);
    }

    PersistenceStatus deleteScriptData(string scopeIdentifier, string scriptIdentifier, string key)
    {
        return deleteGameData(scopeIdentifier, "script." ~ scriptIdentifier ~ "." ~ key);
    }

    // --- Script-authorized wrappers enforcing scope script permissions independently ---

    string[] scriptAuthorizedScopes()
    {
        string[] list;
        auto env = currentEnvironment();
        foreach (id; scopeOrder)
        {
            auto sc = id in scopes;
            if (sc is null) continue;
            if (!environmentMatchesList(sc.allowedEnvironments, env)) continue;
            if (sc.allowScriptRead || sc.allowScriptWrite || sc.allowScriptSave || sc.allowScriptRestore)
            {
                list ~= id;
            }
        }
        return list;
    }

    PersistenceStatus scriptGetData(string scopeIdentifier, string key, out PropertyValue value, out string error)
    {
        auto sc = scopeIdentifier in scopes;
        if (sc is null)
        {
            error = "Unknown persistence scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.scopeNotFound;
        }
        if (!sc.allowScriptRead)
        {
            error = "Scripts are not authorized to read scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.unauthorized;
        }
        if (!gameDataParticipant.getValue(scopeIdentifier, key, value))
        {
            error = "Key '" ~ key ~ "' not found in scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.notFound;
        }
        error = null;
        return PersistenceStatus.success;
    }

    PersistenceStatus scriptSetData(string scopeIdentifier, string key, PropertyValue value, out string error)
    {
        auto sc = scopeIdentifier in scopes;
        if (sc is null)
        {
            error = "Unknown persistence scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.scopeNotFound;
        }
        if (!sc.allowScriptWrite)
        {
            error = "Scripts are not authorized to write scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.unauthorized;
        }
        PersistenceStatus auth = checkWriteAuthority(*sc, error);
        if (auth != PersistenceStatus.success)
        {
            return auth;
        }
        if (!validIdentifier(key))
        {
            error = "Invalid game data key";
            return PersistenceStatus.invalidConfiguration;
        }
        gameDataParticipant.setValue(scopeIdentifier, key, value);
        error = null;
        return PersistenceStatus.success;
    }

    PersistenceStatus scriptDeleteData(string scopeIdentifier, string key, out string error)
    {
        auto sc = scopeIdentifier in scopes;
        if (sc is null)
        {
            error = "Unknown persistence scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.scopeNotFound;
        }
        if (!sc.allowScriptWrite)
        {
            error = "Scripts are not authorized to modify scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.unauthorized;
        }
        PersistenceStatus auth = checkWriteAuthority(*sc, error);
        if (auth != PersistenceStatus.success) return auth;
        if (!gameDataParticipant.deleteValue(scopeIdentifier, key))
        {
            error = "Key not found";
            return PersistenceStatus.notFound;
        }
        error = null;
        return PersistenceStatus.success;
    }

    PersistenceResult scriptSave(string scopeIdentifier, string saveIdentifier,
        string category = "save", string instanceKey = "")
    {
        PersistenceResult res;
        res.scopeIdentifier = scopeIdentifier;
        res.saveIdentifier = saveIdentifier;
        auto sc = scopeIdentifier in scopes;
        if (sc is null)
        {
            res.status = PersistenceStatus.scopeNotFound;
            res.error = "Unknown persistence scope '" ~ scopeIdentifier ~ "'";
            return res;
        }
        if (!sc.allowScriptSave)
        {
            res.status = PersistenceStatus.unauthorized;
            res.error = "Scripts are not authorized to save scope '" ~ scopeIdentifier ~ "'";
            return res;
        }
        return saveScope(scopeIdentifier, saveIdentifier, category, instanceKey);
    }

    PersistenceResult scriptRestore(string scopeIdentifier, string saveIdentifier, string instanceKey = "")
    {
        PersistenceResult res;
        res.scopeIdentifier = scopeIdentifier;
        res.saveIdentifier = saveIdentifier;
        auto sc = scopeIdentifier in scopes;
        if (sc is null)
        {
            res.status = PersistenceStatus.scopeNotFound;
            res.error = "Unknown persistence scope '" ~ scopeIdentifier ~ "'";
            return res;
        }
        if (!sc.allowScriptRestore)
        {
            res.status = PersistenceStatus.unauthorized;
            res.error = "Scripts are not authorized to restore scope '" ~ scopeIdentifier ~ "'";
            return res;
        }
        return restoreScope(scopeIdentifier, saveIdentifier, instanceKey);
    }

    // --- Core Save / Checkpoint / Incremental / Async Operations ---

    PersistenceResult saveScope(string scopeIdentifier, string saveIdentifier,
        string category = "save", string instanceKey = "", string displayName = "",
        string policyOverride = "")
    {
        return performSave(scopeIdentifier, saveIdentifier, category, instanceKey,
            displayName, policyOverride, false, false, PersistenceOperationMode.checkpoint, false);
    }

    PersistenceResult checkpointScope(string scopeIdentifier, string saveIdentifier,
        string instanceKey = "", string displayName = "", string policyOverride = "")
    {
        return performSave(scopeIdentifier, saveIdentifier, "checkpoint", instanceKey,
            displayName, policyOverride, true, false, PersistenceOperationMode.checkpoint, false);
    }

    PersistenceResult updateScopeIncremental(string scopeIdentifier, string saveIdentifier = "live",
        string instanceKey = "", string policyOverride = "")
    {
        return performSave(scopeIdentifier, saveIdentifier, "incremental", instanceKey,
            "", policyOverride, true, false, PersistenceOperationMode.incremental, false);
    }

    /// Captures state coherently on the calling (owner) thread, then writes to storage
    /// asynchronously via Sulfur's native scheduler. Completion events are emitted on the owner thread.
    PersistenceResult saveScopeAsync(string scopeIdentifier, string saveIdentifier,
        string category = "save", string instanceKey = "", string displayName = "",
        string policyOverride = "")
    {
        return performSave(scopeIdentifier, saveIdentifier, category, instanceKey,
            displayName, policyOverride, false, true, PersistenceOperationMode.checkpoint, false);
    }

    /// Saves all currently active scopes independently, reporting per-scope outcomes accurately
    /// without falsely claiming cross-database atomicity.
    PersistenceResult saveAllActiveScopes(string saveIdentifier, string category = "save")
    {
        PersistenceResult aggregate;
        aggregate.saveIdentifier = saveIdentifier;
        aggregate.status = PersistenceStatus.success;

        foreach (scopeId; activeScopeOrder)
        {
            auto active = scopeId in activeScopeMap;
            string inst = active is null ? "" : active.instanceKey;
            PersistenceResult single = saveScope(scopeId, saveIdentifier, category, inst);
            aggregate.scopeOutcomes ~= PersistenceScopeOutcome(
                scopeId, inst, saveIdentifier, single.status, single.sequenceNumber, single.error);
            if (!single.ok() && aggregate.status == PersistenceStatus.success)
            {
                aggregate.status = single.status;
                aggregate.scopeIdentifier = scopeId;
                aggregate.error = single.error;
            }
        }
        return aggregate;
    }

    /// Atomically saves multiple scopes that share one transactional storage provider
    /// inside a single provider transaction (`writeBatch`). Refuses cross-database atomic
    /// claims when scopes span distinct destinations without cross-database atomicity.
    PersistenceResult saveScopesAtomic(const string[] scopeIdentifiers, string saveIdentifier,
        string category = "save", string displayName = "")
    {
        PersistenceResult aggregate;
        aggregate.saveIdentifier = saveIdentifier;

        if (destroyed || engine is null || engine.isDestroyed())
        {
            aggregate.status = PersistenceStatus.contextDestroyed;
            aggregate.error = "Engine context is destroyed";
            return aggregate;
        }
        if (scopeIdentifiers.length == 0)
        {
            aggregate.status = PersistenceStatus.invalidConfiguration;
            aggregate.error = "At least one scope identifier is required for an atomic multi-scope save";
            return aggregate;
        }
        if (!validIdentifier(saveIdentifier))
        {
            aggregate.status = PersistenceStatus.invalidConfiguration;
            aggregate.error = "Invalid save identifier";
            return aggregate;
        }

        struct PreparedScopeSave
        {
            string scopeId;
            string instanceKey;
            ulong nextSeq;
            uint retentionLimit;
            PersistenceBatchOperation op;
            bool partial;
            PersistenceSnapshot changes;
        }

        PreparedScopeSave[] prepared;
        prepared.reserve(scopeIdentifiers.length);
        void keepFailed(PreparedScopeSave[] failed)
        {
            foreach (ref item; failed)
            {
                if (item.partial)
                {
                    keepUndelivered(item.changes);
                }
            }
        }
        PersistenceStorageProvider sharedProvider = null;
        string sharedDestId;

        foreach (scopeId; scopeIdentifiers)
        {
            auto scPtr = scopeId in scopes;
            if (scPtr is null)
            {
                aggregate.status = PersistenceStatus.scopeNotFound;
                aggregate.scopeIdentifier = scopeId;
                aggregate.error = "Persistence scope '" ~ scopeId ~ "' is not registered";
                return aggregate;
            }
            PersistenceScopeDefinition scopeDef = *scPtr;
            string effInstance = resolveInstanceKey(scopeDef, "");

            PersistenceStatus authStatus = checkWriteAuthority(scopeDef, aggregate.error);
            if (authStatus != PersistenceStatus.success)
            {
                aggregate.status = authStatus;
                aggregate.scopeIdentifier = scopeId;
                return aggregate;
            }

            PersistencePolicy policy;
            PersistenceStatus polStatus = resolvePolicy(scopeDef, "", policy, aggregate.error);
            if (polStatus != PersistenceStatus.success)
            {
                aggregate.status = polStatus;
                aggregate.scopeIdentifier = scopeId;
                return aggregate;
            }
            if (!environmentMatchesList(policy.allowedEnvironments, currentEnvironment()))
            {
                aggregate.status = PersistenceStatus.environmentMismatch;
                aggregate.scopeIdentifier = scopeId;
                aggregate.error = "Policy '" ~ policy.identifier ~ "' is not allowed in this execution environment";
                return aggregate;
            }

            RegisteredProvider regProv;
            PersistenceStatus provStatus = resolveStorageProvider(scopeDef, policy, regProv, aggregate.error);
            if (provStatus != PersistenceStatus.success)
            {
                aggregate.status = provStatus;
                aggregate.scopeIdentifier = scopeId;
                return aggregate;
            }
            auto caps = regProv.provider.capabilities();
            if (caps.readOnly)
            {
                aggregate.status = PersistenceStatus.readOnlyStore;
                aggregate.scopeIdentifier = scopeId;
                aggregate.error = "Storage destination '" ~ regProv.provider.destinationIdentifier() ~ "' is read-only";
                return aggregate;
            }
            if (!caps.multiRecordTransactions && !caps.atomicBatch)
            {
                aggregate.status = PersistenceStatus.unsupportedOperation;
                aggregate.scopeIdentifier = scopeId;
                aggregate.error = "Storage destination '" ~ regProv.provider.destinationIdentifier() ~
                    "' does not support atomic multi-record batch transactions";
                return aggregate;
            }
            if (sharedProvider is null)
            {
                sharedProvider = regProv.provider;
                sharedDestId = regProv.provider.destinationIdentifier();
            }
            else if (sharedProvider !is regProv.provider && !caps.crossDatabaseAtomicity)
            {
                aggregate.status = PersistenceStatus.unsupportedOperation;
                aggregate.scopeIdentifier = scopeId;
                aggregate.error = "Atomic multi-scope save cannot span distinct storage destinations ('" ~
                    sharedDestId ~ "' and '" ~ regProv.provider.destinationIdentifier() ~
                    "') without cross-database atomicity";
                return aggregate;
            }

            PersistenceOperationMode opMode = policy.mode;
            bool isIncremental = (opMode == PersistenceOperationMode.incremental ||
                opMode == PersistenceOperationMode.selectiveUpdate);

            PersistenceParticipant[] ordered;
            PersistenceStatus orderStatus = resolveOrderedParticipants(scopeDef, policy, ordered, aggregate.error);
            if (orderStatus != PersistenceStatus.success)
            {
                aggregate.status = orderStatus;
                aggregate.scopeIdentifier = scopeId;
                return aggregate;
            }

            PersistenceCaptureContext captureCtx;
            captureCtx.engine = engine;
            captureCtx.scopeDef = scopeDef;
            captureCtx.policy = policy;
            captureCtx.mode = opMode;
            captureCtx.incremental = isIncremental;

            ulong nextSeq = 1;
            if (auto active = scopeId in activeScopeMap)
            {
                captureCtx.lastCapturedSequence = active.lastSequence;
                nextSeq = active.lastSequence + 1;
            }
            else
            {
                PersistenceRecordMetadata existingMeta;
                string ignoredErr;
                if (regProv.provider.readMetadata(scopeId, effInstance, saveIdentifier,
                        existingMeta, ignoredErr) == PersistenceStatus.success)
                {
                    nextSeq = existingMeta.sequenceNumber + 1;
                }
            }

            PersistenceSnapshot snapshot;
            snapshot.metadata.saveIdentifier = saveIdentifier;
            snapshot.metadata.scopeIdentifier = scopeId;
            snapshot.metadata.instanceKey = effInstance;
            snapshot.metadata.category = category.length == 0 ? "save" : category;
            snapshot.metadata.displayName = displayName.length == 0 ? saveIdentifier : displayName;
            snapshot.metadata.persistenceSchemaVersion = currentPersistenceSchemaVersion;
            snapshot.metadata.saveVersion = saveVersion();
            snapshot.metadata.authority = scopeDef.authority;
            snapshot.metadata.mode = opMode;
            snapshot.metadata.sequenceNumber = nextSeq;
            ulong nowSec = cast(ulong) Clock.currTime().toUnixTime();
            snapshot.metadata.createdUnixSeconds = nowSec;
            snapshot.metadata.modifiedUnixSeconds = nowSec;
            snapshot.metadata.complete = false;
            snapshot.metadata.contentDependencies = installedContentDependencies.dup;
            snapshot.metadata.packageActivationOrder = installedPackageOrder.dup;

            if (engine.configuration().hasManifest())
            {
                auto manifest = engine.configuration().manifest();
                snapshot.metadata.gameIdentifier = manifest.identifier;
                snapshot.metadata.gameVersion = manifest.gameVersion;
            }

            foreach (participant; ordered)
            {
                PersistenceEntry[] pEntries;
                string[] pDeleted;
                PersistenceStatus capStatus = isIncremental
                    ? participant.captureIncremental(captureCtx, pEntries, pDeleted, aggregate.error)
                    : participant.captureState(captureCtx, pEntries, aggregate.error);
                if (capStatus != PersistenceStatus.success)
                {
                    aggregate.status = capStatus;
                    aggregate.scopeIdentifier = scopeId;
                    return aggregate;
                }
                snapshot.entries ~= pEntries;
                snapshot.deletedKeys ~= pDeleted;

                ModuleVersion modVer = ModuleVersion(1, 0, 0);
                ModuleDescriptor modDesc;
                if (engine.modules().lookup(participant.participantIdentifier(), modDesc))
                {
                    modVer = modDesc.semanticVersion;
                }
                snapshot.metadata.modules ~= PersistedModuleVersion(
                    participant.participantIdentifier(), modVer, participant.persistenceSchemaVersion());
            }
            snapshot.metadata.requiredResources = captureCtx.requiredResources.dup;

            PreparedScopeSave item;
            item.partial = isIncremental;
            if (item.partial)
            {
                includeUndelivered(snapshot);
                item.changes = snapshot;
            }
            aggregate.status = reconcileStoredSave(scopeDef, policy, regProv.provider, ordered, snapshot,
                isIncremental, aggregate.error);
            if (!aggregate.ok())
            {
                aggregate.scopeIdentifier = scopeId;
                keepFailed(prepared ~ item);
                return aggregate;
            }
            item.scopeId = scopeId;
            item.instanceKey = effInstance;
            item.nextSeq = nextSeq;
            item.retentionLimit = effectiveRetentionLimit(policy, snapshot.metadata.category);
            item.op = PersistenceBatchOperation(snapshot, isIncremental);
            prepared ~= item;
        }

        PersistenceBatchOperation[] batchOps;
        batchOps.reserve(prepared.length);
        foreach (ref item; prepared)
        {
            emitLifecycleEvent(PersistenceEventKind.saveStarted, PersistenceStatus.success,
                0, item.scopeId, saveIdentifier);
            batchOps ~= item.op;
        }

        PersistenceStatus writeStatus = sharedProvider.writeBatch(batchOps, aggregate.error);
        if (writeStatus != PersistenceStatus.success)
        {
            keepFailed(prepared);
        }

        aggregate.status = writeStatus;
        foreach (ref item; prepared)
        {
            if (writeStatus == PersistenceStatus.success)
            {
                unreadableSlots.remove(persistenceSlotKey(item.scopeId, item.instanceKey, saveIdentifier));
                if (item.retentionLimit > 0)
                {
                    enforceRetention(sharedProvider, item.scopeId, item.instanceKey,
                        item.op.snapshot.metadata.category, item.retentionLimit);
                }
                if (auto active = item.scopeId in activeScopeMap)
                {
                    active.lastSequence = item.nextSeq;
                }
                emitLifecycleEvent(PersistenceEventKind.saveCompleted, PersistenceStatus.success,
                    item.nextSeq, item.scopeId, saveIdentifier);
                aggregate.scopeOutcomes ~= PersistenceScopeOutcome(
                    item.scopeId, item.instanceKey, saveIdentifier,
                    PersistenceStatus.success, item.nextSeq, null);
            }
            else
            {
                emitLifecycleEvent(PersistenceEventKind.saveFailed, writeStatus,
                    0, item.scopeId, saveIdentifier);
                aggregate.scopeOutcomes ~= PersistenceScopeOutcome(
                    item.scopeId, item.instanceKey, saveIdentifier,
                    writeStatus, 0, aggregate.error);
            }
        }
        return aggregate;
    }

    /// Executes automatic or lifecycle-triggered persistence for all matching active scopes.
    PersistenceResult executeTrigger(PersistenceTriggerKind trigger)
    {
        PersistenceResult aggregate;
        aggregate.status = PersistenceStatus.success;

        if (trigger == PersistenceTriggerKind.lifecycleShutdown)
        {
            PropertyValue shutdownEnabled;
            if (engine !is null &&
                engine.configuration().get(persistenceShutdownSaveSetting, shutdownEnabled) &&
                shutdownEnabled.kind == PropertyValueKind.boolean &&
                !shutdownEnabled.booleanValue)
            {
                return aggregate;
            }
        }

        foreach (scopeId; activeScopeOrder)
        {
            auto sc = scopeId in scopes;
            if (sc is null) continue;
            PersistencePolicy policy;
            string polErr;
            if (resolvePolicy(*sc, "", policy, polErr) != PersistenceStatus.success)
            {
                continue;
            }
            bool matched = false;
            foreach (t; policy.triggers)
            {
                if (t == trigger || t == PersistenceTriggerKind.automatic)
                {
                    matched = true;
                    break;
                }
            }
            if (!matched) continue;

            auto active = scopeId in activeScopeMap;
            string inst = active is null ? "" : active.instanceKey;
            string saveId;
            string category;
            if (policy.mode == PersistenceOperationMode.incremental ||
                policy.mode == PersistenceOperationMode.selectiveUpdate)
            {
                saveId = "live";
                category = "incremental";
            }
            else if (trigger == PersistenceTriggerKind.periodic)
            {
                ulong counter = active is null ? 1 : ++active.autosaveCounter;
                saveId = "autosave-" ~ counter.to!string;
                category = "autosave";
            }
            else
            {
                saveId = trigger == PersistenceTriggerKind.lifecycleShutdown ? "shutdown" : "auto";
                category = "autosave";
            }

            saveId = automaticSaveIdentifier(*sc, policy, inst, saveId);
            PersistenceResult single = performSave(scopeId, saveId, category, inst, "", "",
                false, false, policy.mode, false);
            aggregate.scopeOutcomes ~= PersistenceScopeOutcome(
                scopeId, inst, saveId, single.status, single.sequenceNumber, single.error);
            if (!single.ok() && aggregate.status == PersistenceStatus.success)
            {
                aggregate.status = single.status;
                aggregate.scopeIdentifier = scopeId;
                aggregate.error = single.error;
            }
        }
        return aggregate;
    }

    // --- Restoration ---

    /// Reads a save, migrates it to the current versions, validates it and applies it. The stored save
    /// never changes, and a save that cannot be read, migrated or validated leaves the game as it is.
    PersistenceResult restoreScope(string scopeIdentifier, string saveIdentifier,
        string instanceKey = "", string policyOverride = "")
    {
        PreparedRestore prepared;
        PersistenceResult result = prepareRestore(scopeIdentifier, saveIdentifier, prepared,
            instanceKey, policyOverride);
        return result.ok() ? applyPrepared(prepared) : result;
    }

    /// Does everything that can fail because of the save itself, without changing the game. Follow it
    /// with `restorePrepared`, for example after the running game has been closed.
    PersistenceResult prepareRestore(string scopeIdentifier, string saveIdentifier,
        out PreparedRestore prepared, string instanceKey = "", string policyOverride = "")
    {
        PersistenceResult result;
        result.scopeIdentifier = scopeIdentifier;
        result.saveIdentifier = saveIdentifier;

        if (destroyed || engine is null || engine.isDestroyed())
        {
            result.status = PersistenceStatus.contextDestroyed;
            result.error = "Engine context is destroyed";
            return result;
        }

        auto scPtr = scopeIdentifier in scopes;
        if (scPtr is null)
        {
            result.status = PersistenceStatus.scopeNotFound;
            result.error = "Persistence scope '" ~ scopeIdentifier ~ "' is not registered";
            return finishRestoreResult(result);
        }
        auto candidate = new PreparedRestore;
        candidate.scopeDef = *scPtr;
        candidate.instanceKey = resolveInstanceKey(candidate.scopeDef, instanceKey);
        result.instanceKey = candidate.instanceKey;

        if (!environmentMatchesList(candidate.scopeDef.allowedEnvironments, currentEnvironment()))
        {
            result.status = PersistenceStatus.environmentMismatch;
            result.error = "Scope '" ~ scopeIdentifier ~ "' is not allowed in the current execution environment";
            return finishRestoreResult(result);
        }

        result.status = resolvePolicy(candidate.scopeDef, policyOverride, candidate.policy, result.error);
        if (!result.ok())
        {
            return finishRestoreResult(result);
        }

        RegisteredProvider regProv;
        result.status = resolveStorageProvider(candidate.scopeDef, candidate.policy, regProv, result.error);
        if (!result.ok())
        {
            return finishRestoreResult(result);
        }
        candidate.provider = regProv.provider;

        result.status = resolveOrderedParticipants(candidate.scopeDef, candidate.policy,
            candidate.ordered, result.error);
        if (!result.ok())
        {
            return finishRestoreResult(result);
        }

        emitLifecycleEvent(PersistenceEventKind.restoreStarted, PersistenceStatus.success,
            0, scopeIdentifier, saveIdentifier);

        result.status = loadPrepared(candidate, saveIdentifier, result.error);
        if (result.status == PersistenceStatus.notFound &&
            (candidate.scopeDef.missingPolicy == PersistenceMissingPolicy.ignore ||
            candidate.scopeDef.missingPolicy == PersistenceMissingPolicy.initializeDefault))
        {
            candidate.missing = true;
            result.status = PersistenceStatus.success;
            result.error = null;
        }
        if (!result.ok())
        {
            if (result.status != PersistenceStatus.notFound)
            {
                unreadableSlots[persistenceSlotKey(scopeIdentifier, candidate.instanceKey,
                    saveIdentifier)] = true;
            }
            return finishRestoreResult(result);
        }
        result.sequenceNumber = candidate.snapshot.metadata.sequenceNumber;
        prepared = candidate;
        return result;
    }

    /// Applies state from `prepareRestore`, after checking it again against the game as it is now.
    PersistenceResult restorePrepared(PreparedRestore prepared)
    {
        PersistenceResult result;
        if (prepared is null)
        {
            result.status = PersistenceStatus.invalidConfiguration;
            result.error = "No saved state has been prepared";
            return result;
        }
        result.scopeIdentifier = prepared.scopeDef.identifier;
        result.instanceKey = prepared.instanceKey;
        result.saveIdentifier = prepared.snapshot.metadata.saveIdentifier;
        if (destroyed || engine is null || engine.isDestroyed())
        {
            result.status = PersistenceStatus.contextDestroyed;
            result.error = "Engine context is destroyed";
            return result;
        }
        if (!prepared.missing)
        {
            result.status = validatePrepared(prepared, result.error);
            if (!result.ok())
            {
                return finishRestoreResult(result);
            }
        }
        return applyPrepared(prepared);
    }

    /// Migrates a stored save to the current versions and replaces it in one atomic write. When the save
    /// cannot be migrated or validated, or the write fails, the store keeps the original. Loading a save
    /// does not need this: it migrates in memory, and the game's next save has the current version.
    PersistenceResult upgradeSave(string scopeIdentifier, string saveIdentifier, string instanceKey = "")
    {
        PersistenceResult result;
        result.scopeIdentifier = scopeIdentifier;
        result.saveIdentifier = saveIdentifier;
        auto sc = scopeIdentifier in scopes;
        if (sc !is null && !destroyed)
        {
            result.status = checkWriteAuthority(*sc, result.error);
            if (!result.ok())
            {
                return finishSaveResult(result);
            }
            waitPendingAsync();
        }

        PreparedRestore prepared;
        result = prepareRestore(scopeIdentifier, saveIdentifier, prepared, instanceKey);
        if (!result.ok())
        {
            return result;
        }
        if (prepared.missing)
        {
            result.status = PersistenceStatus.notFound;
            result.error = "Save '" ~ saveIdentifier ~ "' does not exist";
            return finishSaveResult(result);
        }
        if (!prepared.migrated)
        {
            return finishSaveResult(result);
        }

        auto metadata = &prepared.snapshot.metadata;
        metadata.modifiedUnixSeconds = cast(ulong) Clock.currTime().toUnixTime();
        if (engine.configuration().hasManifest())
        {
            metadata.gameVersion = engine.configuration().manifest().gameVersion;
        }
        foreach (ref dependency; metadata.contentDependencies)
        {
            foreach (ref installed; installedContentDependencies)
            {
                if (installed.identifier == dependency.identifier && dependency.kind == "game")
                {
                    dependency.versionNumber = installed.versionNumber;
                }
            }
        }
        emitLifecycleEvent(PersistenceEventKind.saveStarted, PersistenceStatus.success,
            0, scopeIdentifier, saveIdentifier);
        synchronized (scopeMutexFor(scopeIdentifier))
        {
            result.status = prepared.provider.capabilities().readOnly
                ? PersistenceStatus.readOnlyStore
                : prepared.provider.writeSnapshot(prepared.snapshot, result.error);
        }
        if (result.status == PersistenceStatus.readOnlyStore && result.error.length == 0)
        {
            result.error = "Storage destination '" ~ prepared.provider.destinationIdentifier() ~
                "' is read-only";
        }
        return finishSaveResult(result);
    }

    private PersistenceStatus loadPrepared(PreparedRestore prepared, string saveIdentifier, out string error)
    {
        PersistenceStatus status;
        synchronized (scopeMutexFor(prepared.scopeDef.identifier))
        {
            status = prepared.provider.readSnapshot(prepared.scopeDef.identifier, prepared.instanceKey,
                saveIdentifier, prepared.snapshot, error);
        }
        if (status != PersistenceStatus.success)
        {
            return status;
        }
        prepared.savedVersion = prepared.snapshot.metadata.saveVersion;
        status = validateSnapshotCompatibility(prepared.scopeDef, prepared.snapshot, error);
        if (status == PersistenceStatus.success)
        {
            status = migrateSnapshot(prepared, error);
        }
        if (status == PersistenceStatus.success)
        {
            status = validateRequiredResources(prepared.snapshot, error);
        }
        if (status == PersistenceStatus.success)
        {
            status = validatePrepared(prepared, error);
        }
        return status;
    }

    private PersistenceRestoreContext restoreContext(PreparedRestore prepared)
    {
        PersistenceRestoreContext context;
        context.engine = engine;
        context.scopeDef = prepared.scopeDef;
        context.policy = prepared.policy;
        context.metadata = prepared.snapshot.metadata;
        context.incrementalRestore =
            (prepared.snapshot.metadata.mode == PersistenceOperationMode.incremental ||
            prepared.snapshot.metadata.mode == PersistenceOperationMode.selectiveUpdate);
        return context;
    }

    private static PersistenceEntry[][string] groupByParticipant(PersistenceEntry[] entries)
    {
        PersistenceEntry[][string] groups;
        foreach (ref entry; entries)
        {
            groups[entry.participantIdentifier] ~= entry;
        }
        return groups;
    }

    private PersistenceStatus validatePrepared(PreparedRestore prepared, out string error)
    {
        auto context = restoreContext(prepared);
        context.stagedValidationOnly = true;
        auto groups = groupByParticipant(prepared.snapshot.entries);
        foreach (participant; prepared.ordered)
        {
            auto entries = participant.participantIdentifier() in groups;
            if (entries is null) continue;
            PersistenceStatus status = participant.validateState(context, *entries, error);
            if (status != PersistenceStatus.success)
            {
                return status;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    private PersistenceResult applyPrepared(PreparedRestore prepared)
    {
        PersistenceResult result;
        result.scopeIdentifier = prepared.scopeDef.identifier;
        result.instanceKey = prepared.instanceKey;
        result.saveIdentifier = prepared.snapshot.metadata.saveIdentifier;
        if (prepared.missing)
        {
            return finishRestoreResult(result);
        }
        string slot = persistenceSlotKey(result.scopeIdentifier, result.instanceKey, result.saveIdentifier);

        // Restore in dependency order.
        auto restoreCtx = restoreContext(prepared);
        auto groups = groupByParticipant(prepared.snapshot.entries);
        foreach (participant; prepared.ordered)
        {
            auto entries = participant.participantIdentifier() in groups;
            if (entries is null) continue;
            result.status = participant.restoreState(restoreCtx, *entries, result.error);
            if (!result.ok())
            {
                unreadableSlots[slot] = true;
                return finishRestoreResult(result);
            }
        }

        // Reconstruct transient native resources & activate restored domains.
        foreach (participant; prepared.ordered)
        {
            result.status = participant.reconstructTransient(restoreCtx, result.error);
            if (!result.ok())
            {
                unreadableSlots[slot] = true;
                return finishRestoreResult(result);
            }
        }

        foreach (domId; restoreCtx.restoredDomains)
        {
            restoredDomainSet[domId] = true;
        }
        if (auto active = result.scopeIdentifier in activeScopeMap)
        {
            active.lastSequence = prepared.snapshot.metadata.sequenceNumber;
        }
        unreadableSlots.remove(slot);

        result.sequenceNumber = prepared.snapshot.metadata.sequenceNumber;
        result.error = null;
        return finishRestoreResult(result);
    }

    // --- Save & Checkpoint Management (Section 15) ---

    PersistenceStatus listSaves(string scopeIdentifier, out PersistenceRecordMetadata[] saves,
        out string error, string instanceKey = "", string categoryFilter = "")
    {
        if (destroyed)
        {
            error = "Engine context is destroyed";
            return PersistenceStatus.contextDestroyed;
        }
        auto sc = scopeIdentifier in scopes;
        if (sc is null)
        {
            error = "Unknown persistence scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.scopeNotFound;
        }
        PersistencePolicy policy;
        PersistenceStatus polSt = resolvePolicy(*sc, "", policy, error);
        if (polSt != PersistenceStatus.success) return polSt;

        RegisteredProvider regProv;
        PersistenceStatus provSt = resolveStorageProvider(*sc, policy, regProv, error);
        if (provSt != PersistenceStatus.success) return provSt;

        string effInst = instanceKey.length != 0 ? instanceKey : sc.instanceKey;
        return regProv.provider.listSaves(scopeIdentifier, effInst, categoryFilter, saves, error);
    }

    PersistenceStatus inspectSave(string scopeIdentifier, string saveIdentifier,
        out PersistenceRecordMetadata metadata, out string error, string instanceKey = "")
    {
        if (destroyed)
        {
            error = "Engine context is destroyed";
            return PersistenceStatus.contextDestroyed;
        }
        auto sc = scopeIdentifier in scopes;
        if (sc is null)
        {
            error = "Unknown persistence scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.scopeNotFound;
        }
        PersistencePolicy policy;
        PersistenceStatus polSt = resolvePolicy(*sc, "", policy, error);
        if (polSt != PersistenceStatus.success) return polSt;

        RegisteredProvider regProv;
        PersistenceStatus provSt = resolveStorageProvider(*sc, policy, regProv, error);
        if (provSt != PersistenceStatus.success) return provSt;

        string effInst = resolveInstanceKey(*sc, instanceKey);
        return regProv.provider.readMetadata(scopeIdentifier, effInst, saveIdentifier, metadata, error);
    }

    PersistenceStatus deleteSave(string scopeIdentifier, string saveIdentifier,
        out string error, string instanceKey = "")
    {
        if (destroyed)
        {
            error = "Engine context is destroyed";
            return PersistenceStatus.contextDestroyed;
        }
        auto sc = scopeIdentifier in scopes;
        if (sc is null)
        {
            error = "Unknown persistence scope '" ~ scopeIdentifier ~ "'";
            return PersistenceStatus.scopeNotFound;
        }
        PersistenceStatus auth = checkWriteAuthority(*sc, error);
        if (auth != PersistenceStatus.success) return auth;

        PersistencePolicy policy;
        PersistenceStatus polSt = resolvePolicy(*sc, "", policy, error);
        if (polSt != PersistenceStatus.success) return polSt;

        RegisteredProvider regProv;
        PersistenceStatus provSt = resolveStorageProvider(*sc, policy, regProv, error);
        if (provSt != PersistenceStatus.success) return provSt;

        string effInst = resolveInstanceKey(*sc, instanceKey);
        PersistenceStatus st;
        synchronized (scopeMutexFor(scopeIdentifier))
        {
            st = regProv.provider.deleteSave(scopeIdentifier, effInst, saveIdentifier, error);
        }
        if (st == PersistenceStatus.success)
        {
            string slot = persistenceSlotKey(scopeIdentifier, effInst, saveIdentifier);
            currentSlots.remove(slot);
            unreadableSlots.remove(slot);
            undelivered.remove(slot);
            emitLifecycleEvent(PersistenceEventKind.scopeDeleted, PersistenceStatus.success,
                0, scopeIdentifier, saveIdentifier);
        }
        return st;
    }

    PersistenceStatus lastStatus(string scopeIdentifier) const
    {
        auto found = scopeIdentifier in lastScopeStatus;
        return found is null ? PersistenceStatus.success : *found;
    }

    string lastError(string scopeIdentifier) const
    {
        auto found = scopeIdentifier in lastScopeError;
        return found is null ? null : *found;
    }

    size_t pendingAsyncOperations()
    {
        synchronized (stateMutex)
        {
            return pendingAsyncCount;
        }
    }

    /// Processes completed async writes on the owner thread and emits lifecycle events.
    void pollCompletedAsync()
    {
        string ignoredErr;
        cast(void) pollCompletedAsyncChecked(ignoredErr);
    }

    private PersistenceStatus pollCompletedAsyncChecked(out string error)
    {
        error = null;
        AsyncWriteTask[] finished;
        synchronized (stateMutex)
        {
            if (completedAsyncTasks.length == 0) return PersistenceStatus.success;
            finished = completedAsyncTasks;
            completedAsyncTasks = null;
        }
        PersistenceStatus firstFailure = PersistenceStatus.success;
        foreach (task; finished)
        {
            if (task.nativeJob !is null)
            {
                sulfur_scheduler_native_result ignored;
                cast(void) sulfur_scheduler_native_job_join(task.nativeJob, &ignored);
                sulfur_scheduler_native_job_release(task.nativeJob);
                task.nativeJob = null;
            }
            import core.memory : GC;
            GC.removeRoot(cast(void*) task);
            lastScopeStatus[task.scopeIdentifier] = task.result.status;
            lastScopeError[task.scopeIdentifier] = task.result.error;
            if (task.result.ok())
            {
                unreadableSlots.remove(persistenceSlotKey(task.scopeIdentifier, task.instanceKey,
                    task.saveIdentifier));
                emitLifecycleEvent(PersistenceEventKind.saveCompleted, PersistenceStatus.success,
                    task.result.sequenceNumber, task.scopeIdentifier, task.saveIdentifier);
            }
            else
            {
                if (task.partial)
                {
                    keepUndelivered(task.changes);
                }
                if (firstFailure == PersistenceStatus.success)
                {
                    firstFailure = task.result.status;
                    error = task.result.error.length != 0
                        ? task.result.error
                        : "Asynchronous persistence write failed for scope '" ~ task.scopeIdentifier ~ "'";
                }
                emitLifecycleEvent(PersistenceEventKind.saveFailed, task.result.status,
                    task.result.sequenceNumber, task.scopeIdentifier, task.saveIdentifier);
            }
        }
        return firstFailure;
    }

    /// Waits for all in-flight asynchronous persistence writes to complete and dispatches events.
    void waitPendingAsync()
    {
        string ignored;
        cast(void) waitPendingAsyncChecked(ignored);
    }

    /// Waits for all in-flight asynchronous persistence writes to complete, dispatches events,
    /// and reports the first write failure if any awaited operation failed.
    PersistenceStatus waitPendingAsyncChecked(out string error)
    {
        AsyncWriteTask[] toJoin;
        synchronized (stateMutex)
        {
            toJoin = activeAsyncTasks.dup;
            activeAsyncTasks = null;
        }
        foreach (task; toJoin)
        {
            if (task !is null && task.nativeJob !is null)
            {
                sulfur_scheduler_native_result ignored;
                cast(void) sulfur_scheduler_native_job_join(task.nativeJob, &ignored);
            }
        }
        return pollCompletedAsyncChecked(error);
    }

    package void onRuntimeTick(ulong deltaNanoseconds)
    {
        if (destroyed) return;
        pollCompletedAsync();

        PropertyValue autoEnabled;
        if (engine !is null &&
            engine.configuration().get(persistenceAutosaveEnabledSetting, autoEnabled) &&
            autoEnabled.kind == PropertyValueKind.boolean &&
            !autoEnabled.booleanValue)
        {
            return;
        }

        ulong overrideIntervalNs = 0;
        PropertyValue intervalVal;
        if (engine !is null &&
            engine.configuration().get(persistenceAutosaveIntervalSetting, intervalVal) &&
            intervalVal.kind == PropertyValueKind.floatingPoint &&
            intervalVal.floatingValue > 0.0)
        {
            overrideIntervalNs = cast(ulong) (intervalVal.floatingValue * 1_000_000_000.0);
        }

        foreach (scopeId; activeScopeOrder)
        {
            auto active = scopeId in activeScopeMap;
            auto sc = scopeId in scopes;
            if (active is null || sc is null) continue;

            PersistencePolicy policy;
            string ignored;
            if (resolvePolicy(*sc, "", policy, ignored) != PersistenceStatus.success) continue;

            bool isPeriodic = false;
            foreach (t; policy.triggers)
            {
                if (t == PersistenceTriggerKind.periodic)
                {
                    isPeriodic = true;
                    break;
                }
            }
            if (!isPeriodic) continue;

            ulong intervalNs = overrideIntervalNs > 0
                ? overrideIntervalNs
                : policy.periodicIntervalNanoseconds;
            if (intervalNs == 0) continue;

            active.periodicElapsedNanoseconds += deltaNanoseconds;
            if (active.periodicElapsedNanoseconds >= intervalNs)
            {
                active.periodicElapsedNanoseconds %= intervalNs;
                ++active.autosaveCounter;
                string saveId = (policy.mode == PersistenceOperationMode.incremental ||
                    policy.mode == PersistenceOperationMode.selectiveUpdate)
                    ? "live"
                    : "autosave-" ~ active.autosaveCounter.to!string;
                string cat = (policy.mode == PersistenceOperationMode.incremental ||
                    policy.mode == PersistenceOperationMode.selectiveUpdate)
                    ? "incremental" : "autosave";
                saveId = automaticSaveIdentifier(*sc, policy, active.instanceKey, saveId);
                cast(void) performSave(scopeId, saveId, cat, active.instanceKey,
                    "", "", false, false, policy.mode, false);
            }
        }
    }

    package void detachRuntimeHooksAndDrain()
    {
        if (runtimeHookInstalled && engine !is null && !engine.isDestroyed())
        {
            cast(void) engine.removeRuntimeHook(runtimeHook);
            runtimeHookInstalled = false;
        }
        waitPendingAsync();
    }

    package void closeAndDestroy()
    {
        if (destroyed) return;
        detachRuntimeHooksAndDrain();
        destroyed = true;

        foreach (participant; registeredParticipants.byValue)
        {
            if (participant !is null)
            {
                participant.releasePersistenceResources();
            }
        }
        foreach (id, ref reg; providers)
        {
            if (reg.ownedByManager && reg.provider !is null)
            {
                if (!reg.closed)
                {
                    string ignored;
                    cast(void) reg.provider.close(ignored);
                    reg.closed = true;
                }
                reg.provider.destroy();
            }
        }
        providers.clear();
        activeScopeMap.clear();
        activeScopeOrder = null;
        scopes.clear();
        scopeOrder = null;
        policies.clear();
        policyOrder = null;
        registeredParticipants.clear();
        participantOrder = null;
    }

    // --- Internal Implementation ---

    private ModuleExecutionEnvironment currentEnvironment()
    {
        return engine is null
            ? ModuleExecutionEnvironment.headless
            : engine.modules().actualExecutionEnvironment();
    }

    private Mutex scopeMutexFor(string scopeIdentifier)
    {
        synchronized (stateMutex)
        {
            if (auto m = scopeIdentifier in scopeWriteMutexes)
            {
                return *m;
            }
            auto created = new Mutex();
            scopeWriteMutexes[scopeIdentifier] = created;
            return created;
        }
    }

    private string resolveInstanceKey(const PersistenceScopeDefinition scopeDef, string explicitKey) const
    {
        if (explicitKey.length != 0) return explicitKey;
        if (auto active = scopeDef.identifier in activeScopeMap)
        {
            if (active.instanceKey.length != 0) return active.instanceKey;
        }
        return scopeDef.instanceKey;
    }

    private PersistenceStatus checkWriteAuthority(const PersistenceScopeDefinition scopeDef, out string error)
    {
        auto env = currentEnvironment();
        if (!environmentMatchesList(scopeDef.allowedEnvironments, env))
        {
            error = "Scope '" ~ scopeDef.identifier ~ "' is not permitted in execution environment " ~
                env.to!string;
            return PersistenceStatus.environmentMismatch;
        }
        if (scopeDef.authority == PersistenceAuthority.readOnly)
        {
            error = "Scope '" ~ scopeDef.identifier ~ "' is read-only";
            return PersistenceStatus.readOnlyStore;
        }
        if (scopeDef.authority == PersistenceAuthority.authoritativeServer)
        {
            if (!hasLocalAuthority() && !(env == ModuleExecutionEnvironment.client && scopeDef.allowClientWrite))
            {
                error = "Current execution environment lacks authority to write authoritative scope '" ~
                    scopeDef.identifier ~ "'";
                return PersistenceStatus.authorityViolation;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    private PersistenceStatus resolvePolicy(const PersistenceScopeDefinition scopeDef,
        string explicitPolicyId, out PersistencePolicy policy, out string error)
    {
        if (explicitPolicyId.length != 0)
        {
            auto found = explicitPolicyId in policies;
            if (found is null)
            {
                error = "Persistence policy '" ~ explicitPolicyId ~ "' not found";
                return PersistenceStatus.policyNotFound;
            }
            policy = clonePolicy(*found);
            error = null;
            return PersistenceStatus.success;
        }
        foreach (polId; scopeDef.policyIdentifiers)
        {
            if (auto found = polId in policies)
            {
                if (environmentMatchesList(found.allowedEnvironments, currentEnvironment()))
                {
                    policy = clonePolicy(*found);
                    error = null;
                    return PersistenceStatus.success;
                }
            }
        }
        foreach (polId; policyOrder)
        {
            auto found = polId in policies;
            if (found is null) continue;
            foreach (targetScope; found.scopes)
            {
                if (targetScope == scopeDef.identifier &&
                    environmentMatchesList(found.allowedEnvironments, currentEnvironment()))
                {
                    policy = clonePolicy(*found);
                    error = null;
                    return PersistenceStatus.success;
                }
            }
        }
        // Default permissive checkpoint policy when no custom policy is bound to the scope.
        policy = PersistencePolicy.init;
        policy.identifier = scopeDef.identifier ~ ".default";
        policy.requiredAuthority = scopeDef.authority;
        error = null;
        return PersistenceStatus.success;
    }

    private PersistenceStatus resolveStorageProvider(const PersistenceScopeDefinition scopeDef,
        const PersistencePolicy policy, out RegisteredProvider regProv, out string error)
    {
        string destId = scopeDef.providerIdentifier;
        if (policy.destinationProvider.length != 0)
        {
            // A policy cannot redirect an authoritative scope to a different unauthorized destination.
            if (destId.length != 0 && destId != policy.destinationProvider &&
                scopeDef.authority == PersistenceAuthority.authoritativeServer)
            {
                error = "Policy '" ~ policy.identifier ~
                    "' cannot redirect authoritative scope '" ~ scopeDef.identifier ~
                    "' to destination '" ~ policy.destinationProvider ~ "'";
                return PersistenceStatus.destinationViolation;
            }
            destId = policy.destinationProvider;
        }
        if (destId.length == 0)
        {
            error = "No storage destination configured for scope '" ~ scopeDef.identifier ~ "'";
            return PersistenceStatus.destinationViolation;
        }
        auto found = destId in providers;
        if (found is null || found.provider is null)
        {
            error = "Storage destination '" ~ destId ~ "' is not registered or authorized";
            return PersistenceStatus.destinationViolation;
        }
        if (scopeDef.authority == PersistenceAuthority.authoritativeServer &&
            found.maxAuthority == PersistenceAuthority.localClient)
        {
            error = "Destination '" ~ destId ~ "' is restricted to localClient authority";
            return PersistenceStatus.destinationViolation;
        }
        regProv = *found;
        error = null;
        return PersistenceStatus.success;
    }

    private PersistenceParticipant[] discoverAllParticipants()
    {
        PersistenceParticipant[] all;
        bool[string] seen;
        foreach (id; participantOrder)
        {
            if (auto found = id in registeredParticipants)
            {
                all ~= *found;
                seen[id] = true;
            }
        }
        if (engine !is null)
        {
            foreach (modId; engine.modules().activeModuleIdentifiers())
            {
                EngineModule active = engine.modules().activeModule(modId);
                auto participant = cast(PersistenceParticipant) active;
                if (participant !is null)
                {
                    string pid = participant.participantIdentifier();
                    if (pid.length != 0 && (pid in seen) is null)
                    {
                        all ~= participant;
                        seen[pid] = true;
                    }
                }
            }
        }
        return all;
    }

    private bool participantAppliesToScope(PersistenceParticipant participant,
        const PersistenceScopeDefinition scopeDef, const PersistencePolicy policy) const
    {
        string pid = participant.participantIdentifier();
        if (!matchesPersistenceRules(policy.participantRules, pid, true))
        {
            return false;
        }
        // Check if capability participants are disabled by policy.
        bool isCore = (pid == coreDomainsParticipantId || pid == coreEntitiesParticipantId ||
            pid == coreComponentsParticipantId || pid == coreRelationshipsParticipantId ||
            pid == coreSystemsParticipantId || pid == coreGameDataParticipantId);
        if (!isCore && !policy.includeCapabilities)
        {
            return false;
        }
        string[] allowedScopes = participant.applicableScopes();
        if (allowedScopes.length == 0)
        {
            return true;
        }
        foreach (s; allowedScopes)
        {
            if (s == scopeDef.identifier || s == "*") return true;
        }
        return false;
    }

    private PersistenceStatus resolveOrderedParticipants(const PersistenceScopeDefinition scopeDef,
        const PersistencePolicy policy, out PersistenceParticipant[] ordered, out string error)
    {
        PersistenceParticipant[] candidates = discoverAllParticipants();
        PersistenceParticipant[string] eligible;
        string[] eligibleOrder;
        foreach (p; candidates)
        {
            if (participantAppliesToScope(p, scopeDef, policy))
            {
                string pid = p.participantIdentifier();
                eligible[pid] = p;
                eligibleOrder ~= pid;
            }
        }

        foreach (reqId; scopeDef.requiredParticipants)
        {
            if ((reqId in eligible) is null)
            {
                error = "Required persistence participant '" ~ reqId ~ "' is not active or registered";
                return PersistenceStatus.missingDependency;
            }
        }

        // Topological sort respecting (restoreStage, restoreDependencies).
        // Dependencies on participants not present in `eligible` are treated as optional
        // unless declared in `scopeDef.requiredParticipants` (checked above).
        size_t[string] inDegree;
        string[][string] dependents;
        foreach (pid; eligibleOrder)
        {
            inDegree[pid] = 0;
        }
        foreach (pid; eligibleOrder)
        {
            auto p = eligible[pid];
            foreach (dep; p.restoreDependencies())
            {
                if (dep == pid)
                {
                    error = "Persistence participant '" ~ pid ~ "' depends on itself";
                    return PersistenceStatus.dependencyCycle;
                }
                if ((dep in eligible) !is null)
                {
                    dependents[dep] ~= pid;
                    ++inDegree[pid];
                }
            }
        }

        string[] ready;
        foreach (pid; eligibleOrder)
        {
            if (inDegree[pid] == 0) ready ~= pid;
        }

        PersistenceParticipant[] sorted;
        while (ready.length > 0)
        {
            // Pick ready participant with lowest restoreStage, breaking ties by identifier.
            size_t bestIdx = 0;
            for (size_t i = 1; i < ready.length; ++i)
            {
                auto a = eligible[ready[i]];
                auto b = eligible[ready[bestIdx]];
                if (a.restoreStage() < b.restoreStage() ||
                    (a.restoreStage() == b.restoreStage() && ready[i] < ready[bestIdx]))
                {
                    bestIdx = i;
                }
            }
            string current = ready[bestIdx];
            ready = ready[0 .. bestIdx] ~ ready[bestIdx + 1 .. $];
            sorted ~= eligible[current];

            if (auto deps = current in dependents)
            {
                foreach (child; *deps)
                {
                    --inDegree[child];
                    if (inDegree[child] == 0)
                    {
                        ready ~= child;
                    }
                }
            }
        }

        if (sorted.length != eligibleOrder.length)
        {
            error = "Circular restoration dependency detected among persistence participants";
            return PersistenceStatus.dependencyCycle;
        }

        ordered = sorted;
        error = null;
        return PersistenceStatus.success;
    }

    private PersistenceResult performSave(string scopeIdentifier, string saveIdentifier,
        string category, string instanceKey, string displayName, string policyOverride,
        bool forceMode, bool asynchronous, PersistenceOperationMode forcedMode, bool ignoredFlag)
    {
        (cast(void) ignoredFlag);
        PersistenceResult result;
        result.scopeIdentifier = scopeIdentifier;
        result.saveIdentifier = saveIdentifier;

        if (destroyed || engine is null || engine.isDestroyed())
        {
            result.status = PersistenceStatus.contextDestroyed;
            result.error = "Engine context is destroyed";
            return result;
        }
        if (!validIdentifier(saveIdentifier))
        {
            result.status = PersistenceStatus.invalidConfiguration;
            result.error = "Invalid save identifier";
            return finishSaveResult(result);
        }

        auto scPtr = scopeIdentifier in scopes;
        if (scPtr is null)
        {
            result.status = PersistenceStatus.scopeNotFound;
            result.error = "Persistence scope '" ~ scopeIdentifier ~ "' is not registered";
            return finishSaveResult(result);
        }
        PersistenceScopeDefinition scopeDef = *scPtr;
        string effInstance = resolveInstanceKey(scopeDef, instanceKey);
        result.instanceKey = effInstance;

        PersistenceStatus authStatus = checkWriteAuthority(scopeDef, result.error);
        if (authStatus != PersistenceStatus.success)
        {
            result.status = authStatus;
            return finishSaveResult(result);
        }

        PersistencePolicy policy;
        PersistenceStatus polStatus = resolvePolicy(scopeDef, policyOverride, policy, result.error);
        if (polStatus != PersistenceStatus.success)
        {
            result.status = polStatus;
            return finishSaveResult(result);
        }
        if (!environmentMatchesList(policy.allowedEnvironments, currentEnvironment()))
        {
            result.status = PersistenceStatus.environmentMismatch;
            result.error = "Policy '" ~ policy.identifier ~ "' is not allowed in this execution environment";
            return finishSaveResult(result);
        }

        RegisteredProvider regProv;
        PersistenceStatus provStatus = resolveStorageProvider(scopeDef, policy, regProv, result.error);
        if (provStatus != PersistenceStatus.success)
        {
            result.status = provStatus;
            return finishSaveResult(result);
        }
        if (regProv.provider.capabilities().readOnly)
        {
            result.status = PersistenceStatus.readOnlyStore;
            result.error = "Storage destination '" ~ regProv.provider.destinationIdentifier() ~ "' is read-only";
            return finishSaveResult(result);
        }

        PersistenceOperationMode opMode = forceMode ? forcedMode : policy.mode;
        bool isIncremental = (opMode == PersistenceOperationMode.incremental ||
            opMode == PersistenceOperationMode.selectiveUpdate);

        PersistenceParticipant[] ordered;
        PersistenceStatus orderStatus = resolveOrderedParticipants(scopeDef, policy, ordered, result.error);
        if (orderStatus != PersistenceStatus.success)
        {
            result.status = orderStatus;
            return finishSaveResult(result);
        }

        emitLifecycleEvent(PersistenceEventKind.saveStarted, PersistenceStatus.success,
            0, scopeIdentifier, saveIdentifier);

        // Coherent synchronous capture on the owner thread.
        PersistenceCaptureContext captureCtx;
        captureCtx.engine = engine;
        captureCtx.scopeDef = scopeDef;
        captureCtx.policy = policy;
        captureCtx.mode = opMode;
        captureCtx.incremental = isIncremental;

        ulong nextSeq = 1;
        if (auto active = scopeIdentifier in activeScopeMap)
        {
            captureCtx.lastCapturedSequence = active.lastSequence;
            nextSeq = active.lastSequence + 1;
        }
        else
        {
            PersistenceRecordMetadata existingMeta;
            string ignoredErr;
            if (regProv.provider.readMetadata(scopeIdentifier, effInstance, saveIdentifier,
                    existingMeta, ignoredErr) == PersistenceStatus.success)
            {
                nextSeq = existingMeta.sequenceNumber + 1;
            }
        }

        PersistenceSnapshot snapshot;
        snapshot.metadata.saveIdentifier = saveIdentifier;
        snapshot.metadata.scopeIdentifier = scopeIdentifier;
        snapshot.metadata.instanceKey = effInstance;
        snapshot.metadata.category = category.length == 0 ? "save" : category;
        snapshot.metadata.displayName = displayName.length == 0 ? saveIdentifier : displayName;
        snapshot.metadata.persistenceSchemaVersion = currentPersistenceSchemaVersion;
        snapshot.metadata.saveVersion = saveVersion();
        snapshot.metadata.authority = scopeDef.authority;
        snapshot.metadata.mode = opMode;
        snapshot.metadata.sequenceNumber = nextSeq;
        ulong nowSec = cast(ulong) Clock.currTime().toUnixTime();
        snapshot.metadata.createdUnixSeconds = nowSec;
        snapshot.metadata.modifiedUnixSeconds = nowSec;
        snapshot.metadata.complete = false;
        snapshot.metadata.contentDependencies = installedContentDependencies.dup;
        snapshot.metadata.packageActivationOrder = installedPackageOrder.dup;

        if (engine.configuration().hasManifest())
        {
            auto manifest = engine.configuration().manifest();
            snapshot.metadata.gameIdentifier = manifest.identifier;
            snapshot.metadata.gameVersion = manifest.gameVersion;
        }

        foreach (participant; ordered)
        {
            PersistenceEntry[] pEntries;
            string[] pDeleted;
            PersistenceStatus capStatus;
            if (isIncremental)
            {
                capStatus = participant.captureIncremental(captureCtx, pEntries, pDeleted, result.error);
            }
            else
            {
                capStatus = participant.captureState(captureCtx, pEntries, result.error);
            }
            if (capStatus != PersistenceStatus.success)
            {
                result.status = capStatus;
                return finishSaveResult(result);
            }
            snapshot.entries ~= pEntries;
            snapshot.deletedKeys ~= pDeleted;

            ModuleVersion modVer = ModuleVersion(1, 0, 0);
            ModuleDescriptor modDesc;
            if (engine.modules().lookup(participant.participantIdentifier(), modDesc))
            {
                modVer = modDesc.semanticVersion;
            }
            snapshot.metadata.modules ~= PersistedModuleVersion(
                participant.participantIdentifier(), modVer, participant.persistenceSchemaVersion());
        }
        snapshot.metadata.requiredResources = captureCtx.requiredResources.dup;

        // What the participants counted as saved, kept for the next write if this one fails.
        bool partial = isIncremental;
        PersistenceSnapshot changes;
        if (partial)
        {
            includeUndelivered(snapshot);
            changes = snapshot;
        }
        result.status = reconcileStoredSave(scopeDef, policy, regProv.provider, ordered, snapshot,
            isIncremental, result.error);
        if (!result.ok())
        {
            if (partial)
            {
                keepUndelivered(changes);
            }
            return finishSaveResult(result);
        }

        uint retentionLimit = effectiveRetentionLimit(policy, snapshot.metadata.category);

        if (asynchronous)
        {
            auto task = new AsyncWriteTask();
            task.manager = this;
            task.provider = regProv.provider;
            task.scopeMutex = scopeMutexFor(scopeIdentifier);
            task.snapshot = cloneSnapshot(snapshot);
            task.incremental = isIncremental;
            task.partial = partial;
            if (partial)
            {
                task.changes = isIncremental ? task.snapshot : cloneSnapshot(changes);
            }
            task.scopeIdentifier = scopeIdentifier;
            task.instanceKey = effInstance;
            task.saveIdentifier = saveIdentifier;
            task.category = snapshot.metadata.category;
            task.retentionLimit = retentionLimit;

            import core.memory : GC;
            GC.addRoot(cast(void*) task);

            synchronized (stateMutex)
            {
                ++pendingAsyncCount;
                activeAsyncTasks ~= task;
            }

            sulfur_status schedStatus = sulfur_scheduler_submit_native(
                &executeAsyncPersistenceJob, cast(void*) task, null, &task.nativeJob);
            if (schedStatus != SULFUR_STATUS_SUCCESS)
            {
                synchronized (stateMutex)
                {
                    if (pendingAsyncCount > 0) --pendingAsyncCount;
                    foreach (idx, t; activeAsyncTasks)
                    {
                        if (t is task)
                        {
                            activeAsyncTasks = activeAsyncTasks[0 .. idx] ~ activeAsyncTasks[idx + 1 .. $];
                            break;
                        }
                    }
                }
                GC.removeRoot(cast(void*) task);
                if (partial)
                {
                    keepUndelivered(changes);
                }
                result.status = PersistenceStatus.storageError;
                result.error = "Failed to schedule asynchronous persistence write";
                return finishSaveResult(result);
            }

            if (auto active = scopeIdentifier in activeScopeMap)
            {
                active.lastSequence = nextSeq;
            }
            result.status = PersistenceStatus.success;
            result.sequenceNumber = nextSeq;
            return result;
        }

        // Synchronous write under per-scope coordination lock; durability is owned by the provider.
        PersistenceStatus writeStatus;
        synchronized (scopeMutexFor(scopeIdentifier))
        {
            if (isIncremental)
            {
                writeStatus = regProv.provider.applyIncremental(snapshot, result.error);
            }
            else
            {
                writeStatus = regProv.provider.writeSnapshot(snapshot, result.error);
            }
            if (writeStatus == PersistenceStatus.success && retentionLimit > 0)
            {
                enforceRetention(regProv.provider, scopeIdentifier, effInstance,
                    snapshot.metadata.category, retentionLimit);
            }
        }

        if (writeStatus != PersistenceStatus.success)
        {
            if (partial)
            {
                keepUndelivered(changes);
            }
            result.status = writeStatus;
            return finishSaveResult(result);
        }
        unreadableSlots.remove(persistenceSlotKey(scopeIdentifier, effInstance, saveIdentifier));

        if (auto active = scopeIdentifier in activeScopeMap)
        {
            active.lastSequence = nextSeq;
        }
        result.status = PersistenceStatus.success;
        result.sequenceNumber = nextSeq;
        result.error = null;
        return finishSaveResult(result);
    }

    package void runAsyncWriteTask(AsyncWriteTask task)
    {
        PersistenceStatus writeStatus;
        string err;
        synchronized (task.scopeMutex)
        {
            if (task.incremental)
            {
                writeStatus = task.provider.applyIncremental(task.snapshot, err);
            }
            else
            {
                writeStatus = task.provider.writeSnapshot(task.snapshot, err);
            }
            if (writeStatus == PersistenceStatus.success && task.retentionLimit > 0)
            {
                enforceRetention(task.provider, task.scopeIdentifier, task.instanceKey,
                    task.category, task.retentionLimit);
            }
        }
        task.result.status = writeStatus;
        task.result.scopeIdentifier = task.scopeIdentifier;
        task.result.instanceKey = task.instanceKey;
        task.result.saveIdentifier = task.saveIdentifier;
        task.result.sequenceNumber = task.snapshot.metadata.sequenceNumber;
        task.result.error = err;
        finishAsyncWriteTask(task);
    }

    package void finishAsyncWriteTask(AsyncWriteTask task)
    {
        task.finished = true;
        synchronized (stateMutex)
        {
            completedAsyncTasks ~= task;
            if (pendingAsyncCount > 0) --pendingAsyncCount;
            foreach (idx, t; activeAsyncTasks)
            {
                if (t is task)
                {
                    activeAsyncTasks = activeAsyncTasks[0 .. idx] ~ activeAsyncTasks[idx + 1 .. $];
                    break;
                }
            }
        }
    }

    private uint effectiveRetentionLimit(const PersistencePolicy policy, string category)
    {
        if (category == "autosave")
        {
            PropertyValue maxVal;
            if (engine !is null &&
                engine.configuration().get(persistenceAutosaveMaxCountSetting, maxVal) &&
                maxVal.kind == PropertyValueKind.unsignedInteger &&
                maxVal.unsignedValue > 0)
            {
                return cast(uint) maxVal.unsignedValue;
            }
            return policy.maxRetainedAutosaves;
        }
        if (category == "checkpoint")
        {
            return policy.maxRetainedCheckpoints;
        }
        return policy.maxRetainedSaves;
    }

    private void enforceRetention(PersistenceStorageProvider provider,
        string scopeIdentifier, string instanceKey, string category, uint maxRetained)
    {
        if (maxRetained == 0) return;
        PersistenceRecordMetadata[] saves;
        string ignored;
        if (provider.listSaves(scopeIdentifier, instanceKey, category, saves, ignored) !=
            PersistenceStatus.success)
        {
            return;
        }
        if (saves.length <= maxRetained) return;
        saves.sort!((a, b) => a.sequenceNumber < b.sequenceNumber);
        size_t toDelete = saves.length - maxRetained;
        for (size_t i = 0; i < toDelete; ++i)
        {
            cast(void) provider.deleteSave(scopeIdentifier, instanceKey,
                saves[i].saveIdentifier, ignored);
        }
    }

    private PersistenceStatus validateSnapshotCompatibility(const PersistenceScopeDefinition scopeDef,
        const PersistenceSnapshot snapshot, out string error)
    {
        if (!snapshot.metadata.complete)
        {
            error = "Saved state '" ~ snapshot.metadata.saveIdentifier ~ "' is incomplete";
            return PersistenceStatus.corruptedData;
        }
        if (snapshot.metadata.scopeIdentifier != scopeDef.identifier)
        {
            error = "Saved scope '" ~ snapshot.metadata.scopeIdentifier ~
                "' does not match requested scope '" ~ scopeDef.identifier ~ "'";
            return PersistenceStatus.validationFailed;
        }
        if (snapshot.metadata.persistenceSchemaVersion == 0 ||
            snapshot.metadata.persistenceSchemaVersion > currentPersistenceSchemaVersion)
        {
            error = "Unsupported persistence schema version " ~
                snapshot.metadata.persistenceSchemaVersion.to!string;
            return PersistenceStatus.incompatibleVersion;
        }
        if (snapshot.metadata.saveVersion == 0)
        {
            error = "Saved state '" ~ snapshot.metadata.saveIdentifier ~ "' has no valid save version";
            return PersistenceStatus.corruptedData;
        }

        if (engine !is null && engine.configuration().hasManifest())
        {
            auto manifest = engine.configuration().manifest();
            if (snapshot.metadata.gameIdentifier.length != 0 &&
                manifest.identifier.length != 0 &&
                snapshot.metadata.gameIdentifier != manifest.identifier)
            {
                error = "Save belongs to game '" ~ snapshot.metadata.gameIdentifier ~
                    "', not active game '" ~ manifest.identifier ~ "'";
                return PersistenceStatus.incompatibleVersion;
            }
            if (!checkSaveVersion(snapshot.metadata, error))
            {
                return PersistenceStatus.incompatibleVersion;
            }
            // A game that versions its saves decides with that version which ones it opens.
            if (declaredSaveVersion == 0 && snapshot.metadata.gameVersion.isValid() &&
                manifest.gameVersion.isValid() &&
                snapshot.metadata.gameVersion.major != manifest.gameVersion.major)
            {
                error = "Save major game version " ~ snapshot.metadata.gameVersion.major.to!string ~
                    " is incompatible with active major version " ~ manifest.gameVersion.major.to!string;
                return PersistenceStatus.incompatibleVersion;
            }
        }

        else if (!checkSaveVersion(snapshot.metadata, error))
        {
            return PersistenceStatus.incompatibleVersion;
        }

        // Validate expansion/mod content dependencies under the scope's package policy.
        // Never silently discards authoritative persisted state and never elevates ContentTrust.
        foreach (reqDep; snapshot.metadata.contentDependencies)
        {
            if (!reqDep.required) continue;
            bool matched = false;
            bool incompatibleMajor = false;
            bool downgraded = false;
            foreach (installed; installedContentDependencies)
            {
                if (installed.identifier == reqDep.identifier)
                {
                    bool versioned = reqDep.kind == "game" && declaredSaveVersion != 0;
                    if (!versioned && reqDep.versionNumber.isValid() && installed.versionNumber.isValid())
                    {
                        if (installed.versionNumber.major != reqDep.versionNumber.major)
                        {
                            incompatibleMajor = true;
                        }
                        else if (installed.versionNumber.isLessThan(reqDep.versionNumber))
                        {
                            downgraded = true;
                        }
                    }
                    matched = true;
                    break;
                }
            }
            if (incompatibleMajor || downgraded)
            {
                if (scopeDef.missingPackagePolicy == PersistenceContentDependencyPolicy.warnAndPreserve &&
                    reqDep.kind != "game")
                {
                    continue;
                }
                error = "Incompatible content dependency '" ~ reqDep.identifier ~ "'";
                return PersistenceStatus.incompatibleVersion;
            }
            if (!matched)
            {
                if (scopeDef.missingPackagePolicy == PersistenceContentDependencyPolicy.warnAndPreserve &&
                    reqDep.kind != "game")
                {
                    continue;
                }
                error = "Missing required content dependency '" ~ reqDep.identifier ~ "'";
                return PersistenceStatus.missingDependency;
            }
        }

        error = null;
        return PersistenceStatus.success;
    }

    private bool checkSaveVersion(const PersistenceRecordMetadata metadata, out string error)
    {
        if (metadata.saveVersion <= saveVersion())
        {
            return true;
        }
        error = "Save '" ~ metadata.saveIdentifier ~ "' comes from a newer version of the game: it has save version " ~
            metadata.saveVersion.to!string ~ ", and this version of the game reads up to " ~ saveVersion().to!string;
        return false;
    }

    /// Validates that required resources exist in registered providers, without elevating trust.
    private PersistenceStatus validateRequiredResources(const PersistenceSnapshot snapshot, out string error)
    {
        if (engine !is null)
        {
            foreach (resRef; snapshot.metadata.requiredResources)
            {
                if (resRef.length == 0) continue;
                string provId;
                ResourceId resId;
                ResourceProvider prov = engine.resources().resolve(resRef, provId, resId);
                if (prov !is null && !prov.exists(resId))
                {
                    error = "Required resource '" ~ resRef ~ "' is missing";
                    return PersistenceStatus.missingDependency;
                }
            }
        }

        error = null;
        return PersistenceStatus.success;
    }

    /// Brings a snapshot to the current versions in memory: first the participants' formats, then the
    /// game's steps in order, and last the component types, which those steps may have renamed.
    private PersistenceStatus migrateSnapshot(PreparedRestore prepared, out string error)
    {
        auto snapshot = &prepared.snapshot;
        foreach (participant; prepared.ordered)
        {
            if (participant is componentParticipant) continue;
            string pid = participant.participantIdentifier();
            PersistenceStatus status = migrateSchema(prepared, pid, participant.persistenceSchemaVersion(),
                participant, (const ref PersistenceEntry entry) => entry.participantIdentifier == pid, error);
            if (status != PersistenceStatus.success)
            {
                return status;
            }
        }

        for (uint from = snapshot.metadata.saveVersion; from < saveVersion(); ++from)
        {
            PersistenceStatus status = applySaveMigration(*snapshot, from, error);
            if (status != PersistenceStatus.success)
            {
                return status;
            }
            snapshot.metadata.saveVersion = from + 1;
            prepared.migrated = true;
        }

        uint[string] componentVersions;
        foreach (ref entry; snapshot.entries)
        {
            TypeDescriptor descriptor;
            string type = propMapString(entry.payload, "typeIdentifier");
            if (entry.participantIdentifier == coreComponentsParticipantId &&
                engine.types().lookup(type, descriptor))
            {
                componentVersions[type] = descriptor.schemaVersion;
            }
        }
        foreach (type, target; componentVersions)
        {
            PersistenceStatus status = migrateSchema(prepared, type, target, null,
                (const ref PersistenceEntry entry) =>
                    entry.participantIdentifier == coreComponentsParticipantId &&
                    propMapString(entry.payload, "typeIdentifier") == type, error);
            if (status != PersistenceStatus.success)
            {
                return status;
            }
        }

        if (prepared.migrated)
        {
            componentParticipant.convertProperties(engine.types(), snapshot.entries);
            dropUnusedResources(*snapshot);
            foreach (ref saved; snapshot.metadata.modules)
            {
                foreach (participant; prepared.ordered)
                {
                    if (participant.participantIdentifier() == saved.identifier)
                    {
                        saved.schemaVersion = participant.persistenceSchemaVersion();
                    }
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    /// Runs the game's migration from save version `from` to the next one.
    private PersistenceStatus applySaveMigration(ref PersistenceSnapshot snapshot, uint from, out string error)
    {
        string label = "Save '" ~ snapshot.metadata.saveIdentifier ~ "': migration from save version " ~
            from.to!string ~ " to " ~ (from + 1).to!string;
        const(PersistenceSaveMigration)* step;
        foreach (ref candidate; saveMigrations)
        {
            if (candidate.fromVersion == from)
            {
                step = &candidate;
            }
        }
        auto code = from in codeMigrations;
        if ((step is null && code is null) || (step !is null && step.requiresCode && code is null))
        {
            error = label ~ (step is null ? " is missing" : " needs code that the game has not registered");
            return PersistenceStatus.missingMigration;
        }
        string problem;
        if (step !is null)
        {
            foreach (i, ref operation; step.operations)
            {
                if (!applyMigrationOperation(snapshot, operation, problem))
                {
                    error = label ~ " failed at operation " ~ (i + 1).to!string ~ ", " ~ problem;
                    return PersistenceStatus.migrationFailed;
                }
            }
        }
        if (code !is null)
        {
            bool done;
            try
            {
                done = (*code)(snapshot, problem);
            }
            catch (Exception ex)
            {
                problem = ex.msg;
            }
            if (!done)
            {
                error = label ~ " failed" ~ (problem.length != 0 ? ": " ~ problem : "");
                return PersistenceStatus.migrationFailed;
            }
        }
        return PersistenceStatus.success;
    }

    /// Brings the entries that `belongs` selects to schema version `target`. Entries saved with different
    /// versions, such as those of an incremental save, each start from their own.
    private PersistenceStatus migrateSchema(PreparedRestore prepared, string identifier, uint target,
        PersistenceParticipant participant, scope bool delegate(const ref PersistenceEntry) belongs,
        out string error)
    {
        PersistenceEntry[][uint] outdated;
        PersistenceEntry[] others;
        foreach (ref entry; prepared.snapshot.entries)
        {
            if (entry.schemaVersion != target && !entry.deleted && belongs(entry))
            {
                outdated[entry.schemaVersion] ~= entry;
            }
            else
            {
                others ~= entry;
            }
        }
        if (outdated.length == 0)
        {
            return PersistenceStatus.success;
        }
        foreach (savedVersion; outdated.keys.sort!((a, b) => a < b))
        {
            auto entries = outdated[savedVersion];
            PersistenceStatus status = runMigrations(identifier, participant, savedVersion, target,
                entries, error);
            if (status != PersistenceStatus.success)
            {
                return status;
            }
            foreach (ref entry; entries)
            {
                entry.schemaVersion = target;
            }
            others ~= entries;
        }
        prepared.snapshot.entries = others;
        prepared.migrated = true;
        return PersistenceStatus.success;
    }

    private PersistenceStatus runMigrations(string identifier, PersistenceParticipant participant,
        uint fromVersion, uint toVersion, ref PersistenceEntry[] entries, out string error)
    {
        string subject = participant is null ? "component '" : "participant '";
        if (fromVersion > toVersion)
        {
            error = "Cannot downgrade " ~ subject ~ identifier ~
                "' from schema version " ~ fromVersion.to!string ~ " to " ~ toVersion.to!string;
            return PersistenceStatus.incompatibleVersion;
        }

        // Chained registered migration handlers come first.
        uint current = fromVersion;
        while (current < toVersion)
        {
            bool stepped = false;
            foreach (ref handler; migrations)
            {
                if (handler.participantIdentifier == identifier &&
                    handler.fromVersion == current &&
                    handler.toVersion > current &&
                    handler.toVersion <= toVersion)
                {
                    bool done;
                    try
                    {
                        done = handler.migrate(handler.fromVersion, handler.toVersion, entries, error);
                    }
                    catch (Exception ex)
                    {
                        error = ex.msg;
                    }
                    if (!done)
                    {
                        if (error.length == 0)
                        {
                            error = "Registered migration handler failed for '" ~ identifier ~ "'";
                        }
                        return PersistenceStatus.migrationFailed;
                    }
                    current = handler.toVersion;
                    stepped = true;
                    break;
                }
            }
            if (!stepped) break;
        }

        if (current < toVersion)
        {
            PersistenceStatus status = participant is null
                ? PersistenceStatus.migrationFailed
                : participant.migrateState(current, toVersion, entries, error);
            if (status != PersistenceStatus.success)
            {
                if (error.length == 0)
                {
                    error = "No migration path for " ~ subject ~ identifier ~ "' from schema version " ~
                        current.to!string ~ " to " ~ toVersion.to!string;
                    return PersistenceStatus.missingMigration;
                }
                return status;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    // --- Protection of stored saves ---

    /// Checks the save that a write is about to replace or extend. A save from a newer version of the game
    /// stays as it is. Changes to a save of an older version are added to a migrated copy of it, and the
    /// whole replaces the original in one write, so that a save never mixes versions.
    private PersistenceStatus reconcileStoredSave(const PersistenceScopeDefinition scopeDef,
        const PersistencePolicy policy, PersistenceStorageProvider provider,
        PersistenceParticipant[] ordered, ref PersistenceSnapshot snapshot, ref bool incremental,
        out string error)
    {
        string scopeId = snapshot.metadata.scopeIdentifier;
        string saveId = snapshot.metadata.saveIdentifier;
        string slot = persistenceSlotKey(scopeId, snapshot.metadata.instanceKey, saveId);
        if (slot in currentSlots)
        {
            return PersistenceStatus.success;
        }

        PersistenceRecordMetadata stored;
        PersistenceStatus status = provider.readMetadata(scopeId, snapshot.metadata.instanceKey, saveId,
            stored, error);
        if (status == PersistenceStatus.success)
        {
            if (!checkSaveVersion(stored, error))
            {
                error ~= ". It was not overwritten.";
                return PersistenceStatus.incompatibleVersion;
            }
            bool outdated = stored.saveVersion < saveVersion();
            foreach (ref saved; stored.modules)
            {
                foreach (participant; ordered)
                {
                    outdated = outdated || (participant.participantIdentifier() == saved.identifier &&
                        participant.persistenceSchemaVersion() != saved.schemaVersion);
                }
            }
            if (incremental && outdated)
            {
                waitPendingAsync();
                auto existing = new PreparedRestore;
                existing.scopeDef = cloneScopeDefinition(scopeDef);
                existing.policy = clonePolicy(policy);
                existing.provider = provider;
                existing.ordered = ordered;
                existing.instanceKey = snapshot.metadata.instanceKey;
                status = loadPrepared(existing, saveId, error);
                if (status != PersistenceStatus.success)
                {
                    return status;
                }
                mergeChanges(existing.snapshot.entries, snapshot);
                snapshot.metadata.createdUnixSeconds = existing.snapshot.metadata.createdUnixSeconds;
                incremental = false;
                // The write may still fail, so the next one looks at the stored save again.
                return PersistenceStatus.success;
            }
        }
        else if (status != PersistenceStatus.notFound && incremental)
        {
            return status;
        }
        currentSlots[slot] = true;
        error = null;
        return PersistenceStatus.success;
    }

    /// Turns the changes in `snapshot` into a complete snapshot based on `base`.
    private static void mergeChanges(PersistenceEntry[] base, ref PersistenceSnapshot snapshot)
    {
        bool[string] replaced;
        foreach (key; snapshot.deletedKeys)
        {
            replaced[key] = true;
        }
        PersistenceEntry[] merged;
        foreach (ref entry; snapshot.entries)
        {
            replaced[persistenceEntryCompositeKey(entry.participantIdentifier, entry.recordKey)] = true;
        }
        foreach (ref entry; base)
        {
            if (persistenceEntryCompositeKey(entry.participantIdentifier, entry.recordKey) !in replaced)
            {
                merged ~= entry;
            }
        }
        foreach (ref entry; snapshot.entries)
        {
            if (!entry.deleted)
            {
                merged ~= entry;
            }
        }
        snapshot.entries = merged;
        snapshot.deletedKeys = null;
    }

    /// Keeps the changes of a failed incremental write. The participants count them as saved.
    private void keepUndelivered(const PersistenceSnapshot changes)
    {
        string slot = persistenceSlotKey(changes.metadata.scopeIdentifier, changes.metadata.instanceKey,
            changes.metadata.saveIdentifier);
        auto kept = slot in undelivered;
        if (kept is null)
        {
            undelivered[slot] = UndeliveredChanges.init;
            kept = slot in undelivered;
        }
        foreach (ref entry; changes.entries)
        {
            string key = persistenceEntryCompositeKey(entry.participantIdentifier, entry.recordKey);
            kept.entries[key] = PersistenceEntry(entry.participantIdentifier, entry.recordKey,
                entry.schemaVersion, entry.deleted, clonePropertyValue(entry.payload));
            kept.deletedKeys.remove(key);
        }
        foreach (key; changes.deletedKeys)
        {
            kept.entries.remove(key);
            kept.deletedKeys[key] = true;
        }
    }

    /// Adds the changes of failed writes that `snapshot` does not supersede, with their present values.
    private void includeUndelivered(ref PersistenceSnapshot snapshot)
    {
        string scopeIdentifier = snapshot.metadata.scopeIdentifier;
        string slot = persistenceSlotKey(scopeIdentifier, snapshot.metadata.instanceKey,
            snapshot.metadata.saveIdentifier);
        auto kept = slot in undelivered;
        if (kept is null)
        {
            return;
        }
        bool[string] superseded;
        foreach (ref entry; snapshot.entries)
        {
            superseded[persistenceEntryCompositeKey(entry.participantIdentifier, entry.recordKey)] = true;
        }
        foreach (key; snapshot.deletedKeys)
        {
            superseded[key] = true;
        }
        foreach (key, ref entry; kept.entries)
        {
            if (key in superseded) continue;
            PropertyValue present;
            if (entry.participantIdentifier == coreGameDataParticipantId)
            {
                if (entry.recordKey.length > 5 &&
                    gameDataParticipant.getValue(scopeIdentifier, entry.recordKey[5 .. $], present))
                {
                    snapshot.entries ~= PersistenceEntry(entry.participantIdentifier, entry.recordKey,
                        entry.schemaVersion, false, present);
                }
                else
                {
                    snapshot.deletedKeys ~= key;
                }
            }
            else if (entry.participantIdentifier == coreDomainsParticipantId ||
                entry.participantIdentifier == coreEntitiesParticipantId ||
                entry.participantIdentifier == coreComponentsParticipantId ||
                entry.participantIdentifier == coreRelationshipsParticipantId)
            {
                // These list everything that exists in every write.
                snapshot.deletedKeys ~= key;
            }
            else
            {
                snapshot.entries ~= entry;
            }
        }
        foreach (key; kept.deletedKeys.byKey)
        {
            if (key !in superseded)
            {
                snapshot.deletedKeys ~= key;
            }
        }
        undelivered.remove(slot);
    }

    /// The save that an automatic trigger writes: `saveIdentifier`, or a numbered variant of it while that
    /// name holds a save that could not be opened or that a newer version of the game wrote.
    private string automaticSaveIdentifier(const PersistenceScopeDefinition scopeDef,
        const PersistencePolicy policy, string instanceKey, string saveIdentifier)
    {
        RegisteredProvider regProv;
        string ignored;
        if (resolveStorageProvider(scopeDef, policy, regProv, ignored) != PersistenceStatus.success)
        {
            return saveIdentifier;
        }
        string effInstance = resolveInstanceKey(scopeDef, instanceKey);
        string candidate = saveIdentifier;
        for (uint suffix = 2;; ++suffix)
        {
            string slot = persistenceSlotKey(scopeDef.identifier, effInstance, candidate);
            if (slot in currentSlots && slot !in unreadableSlots)
            {
                return candidate;
            }
            PersistenceRecordMetadata stored;
            bool newer = regProv.provider.readMetadata(scopeDef.identifier, effInstance, candidate,
                stored, ignored) == PersistenceStatus.success && stored.saveVersion > saveVersion();
            if (!newer && slot !in unreadableSlots)
            {
                return candidate;
            }
            candidate = saveIdentifier ~ "-" ~ suffix.to!string;
        }
    }

    private PersistenceResult finishSaveResult(PersistenceResult res)
    {
        lastScopeStatus[res.scopeIdentifier] = res.status;
        lastScopeError[res.scopeIdentifier] = res.error;
        emitLifecycleEvent(
            res.ok() ? PersistenceEventKind.saveCompleted : PersistenceEventKind.saveFailed,
            res.status, res.sequenceNumber, res.scopeIdentifier, res.saveIdentifier);
        return res;
    }

    private PersistenceResult finishRestoreResult(PersistenceResult res)
    {
        lastScopeStatus[res.scopeIdentifier] = res.status;
        lastScopeError[res.scopeIdentifier] = res.error;
        emitLifecycleEvent(
            res.ok() ? PersistenceEventKind.restoreCompleted : PersistenceEventKind.restoreFailed,
            res.status, res.sequenceNumber, res.scopeIdentifier, res.saveIdentifier);
        return res;
    }

    private void emitLifecycleEvent(PersistenceEventKind kind, PersistenceStatus status,
        ulong seq, string scopeId, string saveId)
    {
        if (engine is null || engine.isDestroyed()) return;
        auto ev = PersistenceLifecycleEvent.make(engine.id(), kind, status, seq, scopeId, saveId);
        cast(void) engine.emitEvent(&persistenceLifecycleEventType, &ev);
    }
}
