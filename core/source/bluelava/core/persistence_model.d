// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.persistence_model;

import bluelava.core.module_descriptors : ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.types : PropertyMapEntry, PropertyPersistence, PropertyValue,
    PropertyValueKind, validIdentifier;

/// Authority classification governing who may write to a persistence scope or destination.
enum PersistenceAuthority : uint
{
    localClient = 0,
    authoritativeServer = 1,
    sharedLocal = 2,
    userLocal = 3,
    readOnly = 4,
}

/// Access mode for a persistence storage destination.
enum PersistenceAccessMode : uint
{
    readWrite = 0,
    readOnly = 1,
}

/// Capture and write mode selected by a persistence policy or operation.
enum PersistenceOperationMode : uint
{
    selectiveUpdate = 0,
    incremental = 1,
    checkpoint = 2,
}

/// Triggers that can initiate automatic or lifecycle-driven persistence.
enum PersistenceTriggerKind : uint
{
    explicitOnly = 0,
    periodic = 1,
    lifecycleStart = 2,
    lifecyclePause = 3,
    lifecycleStop = 4,
    lifecycleShutdown = 5,
    automatic = 6,
}

/// Policy for handling absent saved state when restoring a scope.
enum PersistenceMissingPolicy : uint
{
    fail = 0,
    ignore = 1,
    initializeDefault = 2,
}

/// Game-defined policy for handling missing, disabled, updated, removed, or incompatible
/// content packages when restoring persisted state.
enum PersistenceContentDependencyPolicy : uint
{
    /// Fail restore cleanly without modifying or discarding persisted state.
    fail = 0,
    /// Allow restore when minor/patch versions updated, fail on missing or major-incompatible packages.
    allowCompatibleUpgrade = 1,
    /// Continue restore with warnings when non-base packages are missing or disabled, while preserving saved data.
    warnAndPreserve = 2,
}

/// Status codes returned by persistence operations across Core and storage providers.
enum PersistenceStatus : uint
{
    success = 0,
    invalidConfiguration,
    invalidScope,
    scopeNotFound,
    duplicateScope,
    invalidPolicy,
    policyNotFound,
    duplicatePolicy,
    providerNotFound,
    duplicateProvider,
    participantNotFound,
    duplicateParticipant,
    unauthorized,
    authorityViolation,
    destinationViolation,
    environmentMismatch,
    readOnlyStore,
    notFound,
    alreadyExists,
    corruptedData,
    incompatibleVersion,
    missingDependency,
    migrationFailed,
    validationFailed,
    dependencyCycle,
    captureFailed,
    restoreFailed,
    storageError,
    busy,
    cancelled,
    contextDestroyed,
    unsupportedOperation,
    /// A save is older than the game, and the game has no migration from that version.
    missingMigration,
}

/// Declarative inclusion or exclusion rule matching identifiers with optional prefix wildcards.
struct PersistenceRule
{
    string target;
    bool include = true;
    /// Allows overriding `transient` or `reconstructedFromResource` property metadata, never `runtimeOnly`.
    bool overrideMetadata = false;
}

/// Named, game-defined persistence scope configuration.
struct PersistenceScopeDefinition
{
    string identifier;
    string displayName;
    string providerIdentifier;
    string partitionKey;
    string instanceKey;
    ModuleExecutionEnvironment[] allowedEnvironments;
    PersistenceAuthority authority = PersistenceAuthority.sharedLocal;
    bool allowClientWrite = false;
    bool allowScriptRead = false;
    bool allowScriptWrite = false;
    bool allowScriptSave = false;
    bool allowScriptRestore = false;
    string[] policyIdentifiers;
    string[] relatedScopes;
    string[] requiredParticipants;
    PersistenceMissingPolicy missingPolicy = PersistenceMissingPolicy.fail;
    PersistenceContentDependencyPolicy missingPackagePolicy = PersistenceContentDependencyPolicy.fail;
}

/// Declarative policy determining what participates in persistence, how, and when.
struct PersistencePolicy
{
    string identifier;
    string[] scopes;
    string destinationProvider;
    PersistenceAuthority requiredAuthority = PersistenceAuthority.sharedLocal;
    ModuleExecutionEnvironment[] allowedEnvironments;
    PersistenceOperationMode mode = PersistenceOperationMode.checkpoint;
    PersistenceTriggerKind[] triggers;
    ulong periodicIntervalNanoseconds = 0;
    PersistenceRule[] domainRules;
    PersistenceRule[] entityTagRules;
    PersistenceRule[] entityDefinitionRules;
    PersistenceRule[] componentRules;
    PersistenceRule[] propertyRules;
    PersistenceRule[] participantRules;
    PersistenceRule[] gameDataRules;
    bool includeDomains = true;
    bool includeEntities = true;
    bool includeComponents = true;
    bool includeSystems = true;
    bool includeGameData = true;
    bool includeCapabilities = true;
    uint maxRetainedSaves = 0;
    uint maxRetainedAutosaves = 0;
    uint maxRetainedCheckpoints = 0;
}

/// Version metadata recorded for a participating module or schema inside saved state.
struct PersistedModuleVersion
{
    string identifier;
    ModuleVersion versionNumber;
    uint schemaVersion = 1;
}

/// Expansion, mod, or content package dependency metadata recorded with saved state.
struct PersistedContentDependency
{
    string identifier;
    string kind;
    ModuleVersion versionNumber;
    bool required = true;
}

/// Compatibility, ownership, and management metadata stored with a save or checkpoint.
struct PersistenceRecordMetadata
{
    string saveIdentifier;
    string scopeIdentifier;
    string instanceKey;
    string category = "save";
    string displayName;
    string gameIdentifier;
    ModuleVersion gameVersion;
    uint persistenceSchemaVersion = 1;
    /// The game's own save version (`PersistenceManifestConfig.saveVersion`) the state was written with.
    /// Saves from before games could declare one count as version 1.
    uint saveVersion = 1;
    PersistenceAuthority authority = PersistenceAuthority.sharedLocal;
    PersistenceOperationMode mode = PersistenceOperationMode.checkpoint;
    ulong sequenceNumber = 0;
    ulong createdUnixSeconds = 0;
    ulong modifiedUnixSeconds = 0;
    bool complete = false;
    PersistedModuleVersion[] modules;
    PersistedContentDependency[] contentDependencies;
    string[] packageActivationOrder;
    string[] requiredResources;
    PropertyMapEntry[] customMetadata;
}

/// One library-neutral persisted state entry owned by a participant.
struct PersistenceEntry
{
    string participantIdentifier;
    string recordKey;
    uint schemaVersion = 1;
    bool deleted = false;
    PropertyValue payload;
}

/// Self-contained immutable snapshot or incremental delta crossing the storage boundary.
struct PersistenceSnapshot
{
    PersistenceRecordMetadata metadata;
    PersistenceEntry[] entries;
    string[] deletedKeys;
}

/// One staged write operation inside a library-neutral atomic storage batch.
struct PersistenceBatchOperation
{
    PersistenceSnapshot snapshot;
    bool incremental = false;
}

/// Durability guarantee managed by a persistence storage provider according to its own policy.
/// Blue Lava does not manage provider WAL synchronization, flushing, or checkpointing.
enum PersistenceDurabilityPolicy : uint
{
    /// Volatile or non-durable storage (e.g., in-memory provider).
    none = 0,
    /// Provider-managed grouped, asynchronous, or externally configured durability.
    relaxed = 1,
    /// Provider guarantees successfully committed writes and transactions are durably recoverable.
    strict = 2,
}

/// Capabilities reported by a persistence storage provider.
struct PersistenceStoreCapabilities
{
    bool atomicSingleRecord = false;
    bool atomicBatch = false;
    bool multiRecordTransactions = false;
    bool crossDatabaseAtomicity = false;
    bool binaryPayloads = false;
    bool readOnly = false;
    PersistenceDurabilityPolicy durabilityPolicy = PersistenceDurabilityPolicy.none;
    bool durableCommits = false;
    bool checkedClose = false;
}

/// One declarative change that a save migration makes to saved state.
enum PersistenceMigrationOperationKind : uint
{
    /// Domain `from` becomes `to`, with everything saved in it and every relationship that leads into it.
    renameDomain = 0,
    /// Drops domain `name`, everything saved in it and the relationships that lead into it.
    removeDomain,
    /// Resource or prefab `from` becomes `to` wherever saved state refers to it.
    renameResource,
    /// Domains and entities no longer use resource or prefab `name`.
    removeResource,
    /// Script `from` becomes `to`, with its references and its own saved data.
    renameScript,
    /// Component type `from` becomes `to`.
    renameComponent,
    /// Drops component type `name` from every entity.
    removeComponent,
    /// The steps so far bring component type `name` to its schema version `schemaVersion`.
    upgradeComponent,
    /// Property `from` of `component` becomes `to`.
    renameProperty,
    /// Drops property `name` of `component`, so that it restores with its default.
    removeProperty,
    /// Gives property `name` of `component` the value `value`.
    setProperty,
    /// As `setProperty`, where the property has no saved value.
    addProperty,
    /// Number property `name` of `component` becomes `value * factor + offset`.
    scaleProperty,
    /// Game data `from` becomes `to`. With `script`, the keys are that script's own data, here and below.
    renameData,
    /// Drops game data `name`.
    removeData,
    /// Gives game data `name` the value `value`.
    setData,
    /// As `setData`, where there is no such data.
    addData,
    /// Number `name` in game data becomes `value * factor + offset`.
    scaleData,
}

/// One change of a save migration. `PersistenceMigrationOperationKind` says which fields each kind uses.
struct PersistenceMigrationOperation
{
    PersistenceMigrationOperationKind kind;
    /// Limits the change to saves of one persistence scope. Empty means all of them.
    string scopeIdentifier;
    string component;
    string script;
    string name;
    string from;
    string to;
    PropertyValue value = PropertyValue(PropertyValueKind.unsupported);
    double factor = 1;
    double offset = 0;
    uint schemaVersion = 0;
}

/// A game-defined step that brings saves from version `fromVersion` to `toVersion`, the next one.
struct PersistenceSaveMigration
{
    uint fromVersion;
    uint toVersion;
    PersistenceMigrationOperation[] operations;
    /// The step also needs code that the game registers with `PersistenceManager.registerSaveMigration`.
    bool requiresCode = false;
}

/// Manifest-level persistence definitions declared by a game or simulation.
struct PersistenceManifestConfig
{
    PersistenceScopeDefinition[] scopes;
    PersistencePolicy[] policies;
    string[] defaultActiveScopes;
    string[] participants;
    string defaultSaveCategory = "save";
    /// Version of the game's saved state, raised whenever older saves need a migration. 0 means that the
    /// game does not version its saves: they count as version 1, and a new major version of the game
    /// refuses them. Once it is set, this version alone decides, whatever the game version is.
    uint saveVersion = 0;
    /// Steps from older save versions, in order and without gaps. The last one leads to `saveVersion`.
    PersistenceSaveMigration[] migrations;

    bool isEmpty() const
    {
        return saveVersion == 0 && migrations.length == 0 &&
            scopes.length == 0 &&
            policies.length == 0 &&
            defaultActiveScopes.length == 0 &&
            participants.length == 0 &&
            (defaultSaveCategory.length == 0 || defaultSaveCategory == "save");
    }
}

/// Per-scope outcome reported for multi-scope persistence operations.
struct PersistenceScopeOutcome
{
    string scopeIdentifier;
    string instanceKey;
    string saveIdentifier;
    PersistenceStatus status = PersistenceStatus.success;
    ulong sequenceNumber = 0;
    string error;
}

/// Structured result of a save, checkpoint, incremental update, or restore operation.
struct PersistenceResult
{
    PersistenceStatus status = PersistenceStatus.success;
    string scopeIdentifier;
    string instanceKey;
    string saveIdentifier;
    ulong sequenceNumber = 0;
    string error;
    PersistenceScopeOutcome[] scopeOutcomes;

    bool ok() const
    {
        return status == PersistenceStatus.success;
    }
}

/// Deep copy of a PropertyValue so async storage writes never alias live mutable state.
public PropertyValue clonePropertyValue(const PropertyValue value)
{
    PropertyValue copy;
    copy.kind = value.kind;
    copy.booleanValue = value.booleanValue;
    copy.signedValue = value.signedValue;
    copy.unsignedValue = value.unsignedValue;
    copy.floatingValue = value.floatingValue;
    copy.stringValue = value.stringValue.length == 0 ? null : value.stringValue.idup;
    if (value.arrayValue.length != 0)
    {
        PropertyValue[] items;
        items.reserve(value.arrayValue.length);
        foreach (ref item; value.arrayValue)
        {
            items ~= clonePropertyValue(item);
        }
        copy.arrayValue = cast(immutable) items;
    }
    if (value.mapValue.length != 0)
    {
        PropertyMapEntry[] entries;
        entries.reserve(value.mapValue.length);
        foreach (ref entry; value.mapValue)
        {
            entries ~= PropertyMapEntry(entry.key.idup, clonePropertyValue(entry.value));
        }
        copy.mapValue = cast(immutable) entries;
    }
    if (value.bytesValue.length != 0)
    {
        copy.bytesValue = value.bytesValue.idup;
    }
    return copy;
}

/// Deep copy of a PersistenceScopeDefinition.
public PersistenceScopeDefinition cloneScopeDefinition(const PersistenceScopeDefinition source)
{
    PersistenceScopeDefinition copy;
    copy.identifier = source.identifier.idup;
    copy.displayName = source.displayName.idup;
    copy.providerIdentifier = source.providerIdentifier.idup;
    copy.partitionKey = source.partitionKey.idup;
    copy.instanceKey = source.instanceKey.idup;
    copy.allowedEnvironments = source.allowedEnvironments.dup;
    copy.authority = source.authority;
    copy.allowClientWrite = source.allowClientWrite;
    copy.allowScriptRead = source.allowScriptRead;
    copy.allowScriptWrite = source.allowScriptWrite;
    copy.allowScriptSave = source.allowScriptSave;
    copy.allowScriptRestore = source.allowScriptRestore;
    copy.policyIdentifiers = source.policyIdentifiers.dup;
    copy.relatedScopes = source.relatedScopes.dup;
    copy.requiredParticipants = source.requiredParticipants.dup;
    copy.missingPolicy = source.missingPolicy;
    copy.missingPackagePolicy = source.missingPackagePolicy;
    return copy;
}

/// Deep copy of a PersistencePolicy.
public PersistencePolicy clonePolicy(const PersistencePolicy source)
{
    PersistencePolicy copy;
    copy.identifier = source.identifier.idup;
    copy.scopes = source.scopes.dup;
    copy.destinationProvider = source.destinationProvider.idup;
    copy.requiredAuthority = source.requiredAuthority;
    copy.allowedEnvironments = source.allowedEnvironments.dup;
    copy.mode = source.mode;
    copy.triggers = source.triggers.dup;
    copy.periodicIntervalNanoseconds = source.periodicIntervalNanoseconds;
    copy.domainRules = source.domainRules.dup;
    copy.entityTagRules = source.entityTagRules.dup;
    copy.entityDefinitionRules = source.entityDefinitionRules.dup;
    copy.componentRules = source.componentRules.dup;
    copy.propertyRules = source.propertyRules.dup;
    copy.participantRules = source.participantRules.dup;
    copy.gameDataRules = source.gameDataRules.dup;
    copy.includeDomains = source.includeDomains;
    copy.includeEntities = source.includeEntities;
    copy.includeComponents = source.includeComponents;
    copy.includeSystems = source.includeSystems;
    copy.includeGameData = source.includeGameData;
    copy.includeCapabilities = source.includeCapabilities;
    copy.maxRetainedSaves = source.maxRetainedSaves;
    copy.maxRetainedAutosaves = source.maxRetainedAutosaves;
    copy.maxRetainedCheckpoints = source.maxRetainedCheckpoints;
    return copy;
}

/// Deep copy of a PersistenceSnapshot.
public PersistenceSnapshot cloneSnapshot(const PersistenceSnapshot source)
{
    PersistenceSnapshot copy;
    copy.metadata = cloneMetadata(source.metadata);
    copy.entries.reserve(source.entries.length);
    foreach (ref entry; source.entries)
    {
        copy.entries ~= PersistenceEntry(
            entry.participantIdentifier.idup,
            entry.recordKey.idup,
            entry.schemaVersion,
            entry.deleted,
            clonePropertyValue(entry.payload));
    }
    copy.deletedKeys.reserve(source.deletedKeys.length);
    foreach (key; source.deletedKeys)
    {
        copy.deletedKeys ~= key.idup;
    }
    return copy;
}

/// Deep copy of PersistenceRecordMetadata.
public PersistenceRecordMetadata cloneMetadata(const PersistenceRecordMetadata source)
{
    PersistenceRecordMetadata copy;
    copy.saveIdentifier = source.saveIdentifier.idup;
    copy.scopeIdentifier = source.scopeIdentifier.idup;
    copy.instanceKey = source.instanceKey.idup;
    copy.category = source.category.idup;
    copy.displayName = source.displayName.idup;
    copy.gameIdentifier = source.gameIdentifier.idup;
    copy.gameVersion = source.gameVersion;
    copy.persistenceSchemaVersion = source.persistenceSchemaVersion;
    copy.saveVersion = source.saveVersion;
    copy.authority = source.authority;
    copy.mode = source.mode;
    copy.sequenceNumber = source.sequenceNumber;
    copy.createdUnixSeconds = source.createdUnixSeconds;
    copy.modifiedUnixSeconds = source.modifiedUnixSeconds;
    copy.complete = source.complete;
    copy.modules = source.modules.dup;
    copy.contentDependencies = source.contentDependencies.dup;
    copy.packageActivationOrder = source.packageActivationOrder.dup;
    copy.requiredResources = source.requiredResources.dup;
    if (source.customMetadata.length != 0)
    {
        copy.customMetadata.reserve(source.customMetadata.length);
        foreach (ref entry; source.customMetadata)
        {
            copy.customMetadata ~= PropertyMapEntry(entry.key.idup, clonePropertyValue(entry.value));
        }
    }
    return copy;
}

/// Deep copy of a PersistenceSaveMigration.
public PersistenceSaveMigration cloneSaveMigration(const PersistenceSaveMigration source)
{
    PersistenceSaveMigration copy;
    copy.fromVersion = source.fromVersion;
    copy.toVersion = source.toVersion;
    copy.requiresCode = source.requiresCode;
    foreach (ref op; source.operations)
    {
        copy.operations ~= PersistenceMigrationOperation(op.kind, op.scopeIdentifier, op.component,
            op.script, op.name, op.from, op.to, clonePropertyValue(op.value), op.factor, op.offset,
            op.schemaVersion);
    }
    return copy;
}

/// Evaluates whether `pattern` matches `candidate` (`*` matches all; trailing `*` matches prefix).
public bool persistencePatternMatches(string pattern, string candidate)
{
    if (pattern.length == 0)
    {
        return false;
    }
    if (pattern == "*")
    {
        return true;
    }
    if (pattern[$ - 1] == '*')
    {
        string prefix = pattern[0 .. $ - 1];
        return candidate.length >= prefix.length && candidate[0 .. prefix.length] == prefix;
    }
    return pattern == candidate;
}

/// Evaluates an ordered list of inclusion/exclusion rules against `candidate`.
/// If any inclusion rules exist, the candidate starts excluded unless matched by an inclusion rule.
/// Later matching rules override earlier ones.
public bool matchesPersistenceRules(const PersistenceRule[] rules, string candidate,
    bool defaultMatch = true)
{
    if (rules.length == 0)
    {
        return defaultMatch;
    }
    bool hasIncludeRule = false;
    foreach (ref rule; rules)
    {
        if (rule.include)
        {
            hasIncludeRule = true;
            break;
        }
    }
    bool included = hasIncludeRule ? false : defaultMatch;
    foreach (ref rule; rules)
    {
        if (persistencePatternMatches(rule.target, candidate))
        {
            included = rule.include;
        }
    }
    return included;
}

/// Evaluates property selection rules while respecting PropertyPersistence metadata.
/// `PropertyPersistence.runtimeOnly` can never be overridden.
public bool propertySelectedByPolicy(const PersistenceRule[] propertyRules,
    string componentTypeIdentifier, string propertyIdentifier,
    PropertyPersistence persistence)
{
    if (persistence == PropertyPersistence.runtimeOnly)
    {
        return false;
    }
    bool defaultEligible = (persistence == PropertyPersistence.persistent);
    if (propertyRules.length == 0)
    {
        return defaultEligible;
    }

    string qualified = componentTypeIdentifier.length == 0
        ? propertyIdentifier
        : componentTypeIdentifier ~ "." ~ propertyIdentifier;

    bool hasInclude = false;
    bool matchedAny = false;
    bool decision = defaultEligible;
    bool overrideAllowed = false;
    foreach (ref rule; propertyRules)
    {
        if (rule.include)
        {
            hasInclude = true;
        }
        if (persistencePatternMatches(rule.target, qualified) ||
            persistencePatternMatches(rule.target, propertyIdentifier))
        {
            matchedAny = true;
            decision = rule.include;
            overrideAllowed = rule.overrideMetadata;
        }
    }

    if (!matchedAny)
    {
        return hasInclude ? false : defaultEligible;
    }
    if (!decision)
    {
        return false;
    }
    if (!defaultEligible && !overrideAllowed)
    {
        return false;
    }
    return true;
}

/// Validates a scope definition.
public bool validateScopeDefinition(const PersistenceScopeDefinition scopeDef, out string error)
{
    if (!validIdentifier(scopeDef.identifier))
    {
        error = "Invalid persistence scope identifier";
        return false;
    }
    if (scopeDef.providerIdentifier.length != 0 && !validIdentifier(scopeDef.providerIdentifier))
    {
        error = "Invalid persistence provider identifier on scope '" ~ scopeDef.identifier ~ "'";
        return false;
    }
    if (scopeDef.authority > PersistenceAuthority.readOnly)
    {
        error = "Invalid persistence authority on scope '" ~ scopeDef.identifier ~ "'";
        return false;
    }
    if (scopeDef.missingPolicy > PersistenceMissingPolicy.initializeDefault)
    {
        error = "Invalid missing policy on scope '" ~ scopeDef.identifier ~ "'";
        return false;
    }
    if (scopeDef.missingPackagePolicy > PersistenceContentDependencyPolicy.warnAndPreserve)
    {
        error = "Invalid missing package policy on scope '" ~ scopeDef.identifier ~ "'";
        return false;
    }
    foreach (env; scopeDef.allowedEnvironments)
    {
        if (env < ModuleExecutionEnvironment.client ||
            env > ModuleExecutionEnvironment.sharedEnvironment)
        {
            error = "Invalid execution environment on scope '" ~ scopeDef.identifier ~ "'";
            return false;
        }
    }
    foreach (policyId; scopeDef.policyIdentifiers)
    {
        if (!validIdentifier(policyId))
        {
            error = "Invalid policy identifier referenced by scope '" ~ scopeDef.identifier ~ "'";
            return false;
        }
    }
    foreach (rel; scopeDef.relatedScopes)
    {
        if (!validIdentifier(rel) || rel == scopeDef.identifier)
        {
            error = "Invalid related scope referenced by scope '" ~ scopeDef.identifier ~ "'";
            return false;
        }
    }
    return true;
}

/// Validates a declarative persistence policy.
public bool validatePersistencePolicy(const PersistencePolicy policy, out string error)
{
    if (!validIdentifier(policy.identifier))
    {
        error = "Invalid persistence policy identifier";
        return false;
    }
    if (policy.mode > PersistenceOperationMode.checkpoint)
    {
        error = "Invalid operation mode on persistence policy '" ~ policy.identifier ~ "'";
        return false;
    }
    if (policy.requiredAuthority > PersistenceAuthority.readOnly)
    {
        error = "Invalid required authority on persistence policy '" ~ policy.identifier ~ "'";
        return false;
    }
    if (policy.destinationProvider.length != 0 && !validIdentifier(policy.destinationProvider))
    {
        error = "Invalid destination provider on persistence policy '" ~ policy.identifier ~ "'";
        return false;
    }
    foreach (env; policy.allowedEnvironments)
    {
        if (env < ModuleExecutionEnvironment.client ||
            env > ModuleExecutionEnvironment.sharedEnvironment)
        {
            error = "Invalid execution environment on persistence policy '" ~ policy.identifier ~ "'";
            return false;
        }
    }
    foreach (trigger; policy.triggers)
    {
        if (trigger > PersistenceTriggerKind.automatic)
        {
            error = "Invalid trigger on persistence policy '" ~ policy.identifier ~ "'";
            return false;
        }
        if (trigger == PersistenceTriggerKind.periodic && policy.periodicIntervalNanoseconds == 0)
        {
            error = "Periodic persistence policy '" ~ policy.identifier ~
                "' must declare a positive periodicIntervalNanoseconds";
            return false;
        }
    }
    return true;
}

/// Validates one operation of a save migration.
public bool validateMigrationOperation(const PersistenceMigrationOperation op, out string error)
{
    import std.conv : to;
    import std.math : isFinite;

    alias Kind = PersistenceMigrationOperationKind;
    if (op.kind > Kind.scaleData)
    {
        error = "unknown migration operation " ~ (cast(uint) op.kind).to!string;
        return false;
    }
    string what = op.kind.to!string;
    bool renames = op.kind == Kind.renameDomain || op.kind == Kind.renameResource ||
        op.kind == Kind.renameScript || op.kind == Kind.renameComponent ||
        op.kind == Kind.renameProperty || op.kind == Kind.renameData;
    if (renames)
    {
        if (!validIdentifier(op.from) || !validIdentifier(op.to) || op.from == op.to)
        {
            error = what ~ " needs two different identifiers, 'from' and 'to'";
            return false;
        }
    }
    else if (!validIdentifier(op.name))
    {
        error = what ~ " does not say what it changes";
        return false;
    }
    bool property = op.kind >= Kind.renameProperty && op.kind <= Kind.scaleProperty;
    if (property && !validIdentifier(op.component))
    {
        error = what ~ " needs a 'component'";
        return false;
    }
    if (op.script.length != 0 && !validIdentifier(op.script))
    {
        error = what ~ " names an invalid 'script'";
        return false;
    }
    if (op.kind == Kind.upgradeComponent && op.schemaVersion == 0)
    {
        error = what ~ " needs the component's new 'version'";
        return false;
    }
    bool gives = op.kind == Kind.setProperty || op.kind == Kind.addProperty ||
        op.kind == Kind.setData || op.kind == Kind.addData;
    if (gives && op.value.kind == PropertyValueKind.unsupported)
    {
        error = what ~ " needs a 'value'";
        return false;
    }
    if (!isFinite(op.factor) || !isFinite(op.offset))
    {
        error = what ~ " needs a finite 'factor' and 'offset'";
        return false;
    }
    return true;
}

/// Validates that save migrations follow each other without gaps and end at `saveVersion`.
public bool validateSaveMigrations(uint saveVersion, const PersistenceSaveMigration[] migrations,
    out string error)
{
    import std.conv : to;

    foreach (i, ref step; migrations)
    {
        string label = "Save migration from version " ~ step.fromVersion.to!string;
        if (step.fromVersion == 0 || step.toVersion != step.fromVersion + 1)
        {
            error = label ~ " to " ~ step.toVersion.to!string ~
                " is invalid: versions start at 1 and each migration leads to the next version";
            return false;
        }
        if (i != 0 && step.fromVersion != migrations[i - 1].toVersion)
        {
            error = label ~ " does not follow the one to version " ~
                migrations[i - 1].toVersion.to!string;
            return false;
        }
        foreach (ref op; step.operations)
        {
            string problem;
            if (!validateMigrationOperation(op, problem))
            {
                error = label ~ ": " ~ problem;
                return false;
            }
        }
    }
    if (migrations.length != 0 && migrations[$ - 1].toVersion != saveVersion)
    {
        error = "The last save migration leads to version " ~ migrations[$ - 1].toVersion.to!string ~
            ", but saveVersion is " ~ saveVersion.to!string;
        return false;
    }
    return true;
}

/// Validates manifest-level persistence configuration.
public bool validatePersistenceManifestConfig(const PersistenceManifestConfig config, out string error)
{
    bool[string] seenScopes;
    foreach (ref scopeDef; config.scopes)
    {
        if (!validateScopeDefinition(scopeDef, error))
        {
            return false;
        }
        if ((scopeDef.identifier in seenScopes) !is null)
        {
            error = "Duplicate persistence scope '" ~ scopeDef.identifier ~ "'";
            return false;
        }
        seenScopes[scopeDef.identifier] = true;
    }

    bool[string] seenPolicies;
    foreach (ref policy; config.policies)
    {
        if (!validatePersistencePolicy(policy, error))
        {
            return false;
        }
        if ((policy.identifier in seenPolicies) !is null)
        {
            error = "Duplicate persistence policy '" ~ policy.identifier ~ "'";
            return false;
        }
        seenPolicies[policy.identifier] = true;
    }

    foreach (ref scopeDef; config.scopes)
    {
        foreach (policyId; scopeDef.policyIdentifiers)
        {
            if ((policyId in seenPolicies) is null)
            {
                error = "Scope '" ~ scopeDef.identifier ~ "' references unknown policy '" ~ policyId ~ "'";
                return false;
            }
        }
        foreach (rel; scopeDef.relatedScopes)
        {
            if ((rel in seenScopes) is null)
            {
                error = "Scope '" ~ scopeDef.identifier ~ "' references unknown related scope '" ~ rel ~ "'";
                return false;
            }
        }
    }

    foreach (scopeId; config.defaultActiveScopes)
    {
        if ((scopeId in seenScopes) is null)
        {
            error = "Default active scope '" ~ scopeId ~ "' is not declared";
            return false;
        }
    }

    foreach (participantId; config.participants)
    {
        if (!validIdentifier(participantId))
        {
            error = "Invalid persistence participant identifier in manifest";
            return false;
        }
    }

    if (!validateSaveMigrations(config.saveVersion, config.migrations, error))
    {
        return false;
    }
    foreach (ref step; config.migrations)
    {
        foreach (ref op; step.operations)
        {
            if (op.scopeIdentifier.length != 0 && (op.scopeIdentifier in seenScopes) is null)
            {
                error = "A save migration names the unknown scope '" ~ op.scopeIdentifier ~ "'";
                return false;
            }
        }
    }

    return true;
}

/// Convenience constructors for portable PropertyValue instances.
public PropertyValue propBool(bool v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.boolean;
    p.booleanValue = v;
    return p;
}

public PropertyValue propInt(long v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.signedInteger;
    p.signedValue = v;
    return p;
}

public PropertyValue propUint(ulong v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.unsignedInteger;
    p.unsignedValue = v;
    return p;
}

public PropertyValue propFloat(double v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.floatingPoint;
    p.floatingValue = v;
    return p;
}

public PropertyValue propString(string v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.string;
    p.stringValue = v is null ? "" : v;
    return p;
}

public PropertyValue propBytes(const(ubyte)[] v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.bytes;
    p.bytesValue = v.idup;
    return p;
}

public PropertyValue propArray(PropertyValue[] items)
{
    PropertyValue p;
    p.kind = PropertyValueKind.array;
    p.arrayValue = cast(immutable) items;
    return p;
}

public PropertyValue propMap(PropertyMapEntry[] entries)
{
    PropertyValue p;
    p.kind = PropertyValueKind.map;
    p.mapValue = cast(immutable) entries;
    return p;
}

/// Lookup helper on a `PropertyValueKind.map` value.
public bool propMapGet(const PropertyValue mapVal, string key, out PropertyValue found)
{
    if (mapVal.kind != PropertyValueKind.map)
    {
        return false;
    }
    foreach (ref entry; mapVal.mapValue)
    {
        if (entry.key == key)
        {
            found = entry.value;
            return true;
        }
    }
    return false;
}

public string propMapString(const PropertyValue mapVal, string key, string fallback = "")
{
    PropertyValue f;
    return (propMapGet(mapVal, key, f) && f.kind == PropertyValueKind.string)
        ? f.stringValue : fallback;
}

public long propMapInt(const PropertyValue mapVal, string key, long fallback = 0)
{
    PropertyValue f;
    if (!propMapGet(mapVal, key, f)) return fallback;
    if (f.kind == PropertyValueKind.signedInteger || f.kind == PropertyValueKind.enumeration)
        return f.signedValue;
    if (f.kind == PropertyValueKind.unsignedInteger)
        return cast(long) f.unsignedValue;
    return fallback;
}

public ulong propMapUint(const PropertyValue mapVal, string key, ulong fallback = 0)
{
    PropertyValue f;
    if (!propMapGet(mapVal, key, f)) return fallback;
    if (f.kind == PropertyValueKind.unsignedInteger)
        return f.unsignedValue;
    if (f.kind == PropertyValueKind.signedInteger && f.signedValue >= 0)
        return cast(ulong) f.signedValue;
    return fallback;
}

public double propMapFloat(const PropertyValue mapVal, string key, double fallback = 0.0)
{
    PropertyValue f;
    if (!propMapGet(mapVal, key, f)) return fallback;
    if (f.kind == PropertyValueKind.floatingPoint) return f.floatingValue;
    if (f.kind == PropertyValueKind.signedInteger) return cast(double) f.signedValue;
    if (f.kind == PropertyValueKind.unsignedInteger) return cast(double) f.unsignedValue;
    return fallback;
}

public bool propMapBool(const PropertyValue mapVal, string key, bool fallback = false)
{
    PropertyValue f;
    return (propMapGet(mapVal, key, f) && f.kind == PropertyValueKind.boolean)
        ? f.booleanValue : fallback;
}
