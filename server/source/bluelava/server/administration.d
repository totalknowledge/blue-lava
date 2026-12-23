// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.server.administration;

import bluelava.admin.protocol;
import bluelava.core.authentication : AuthenticationOutcome, AuthenticationResult, ParticipantCredential;
import bluelava.core.configuration : ConfigurationScope, settingAdminEnabled, settingAdminListen,
    settingAdminRoute;
import bluelava.core.context : EngineContext, EngineExecutionMode;
import bluelava.core.domain : Domain, DomainLifecycleState, DomainStatus;
import bluelava.core.membership : DomainMembership;
import bluelava.core.module_descriptors : BlueLavaEngineVersion, ModuleDescriptor;
import bluelava.core.participant : ParticipantDisconnectReason, ParticipantId, ParticipantInfo,
    ParticipantKind, ParticipantState, ParticipantStatus;
import bluelava.core.persistence : PersistenceManager;
import bluelava.core.persistence_model : PersistenceRecordMetadata, PersistenceResult, PersistenceStatus,
    propArray, propBool, propMap, propMapGet, propMapString, propString, propUint;
import bluelava.core.protocol : ProtocolMessage, ProtocolMessageRegistry, ProtocolMessageType,
    ProtocolStatus, decodeProtocolFrame, encodeProtocolFrame, defaultMaximumFrameBytes;
import bluelava.core.serialization : SerializationWorkload, resolveSerializationBudgets;
import bluelava.core.session : SessionResult, SessionState;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.sulfur.native;
import std.conv : to;
import std.datetime.systime : Clock;
import std.stdio : stderr;

struct AdminAuditRecord
{
    long timestamp;
    string principal;
    string operation;
    string resources;
    string requestId;
    string outcome;
    string diagnostic;
}

private struct QueuedAdmin
{
    ulong connection;
    string requestId;
    string operation;
    PropertyValue parameters;
    string principal;
    string[] permissions;
}

private struct PendingSave
{
    bool active;
    ulong connection;
    string requestId;
    string scopeId;
    string principal;
}

private final class AdminConnection
{
    ulong id;
    bool authenticated;
    string principal;
    string displayName;
    string[] permissions;
}

/// Administrative sessions for one server. Connections are not gameplay participants.
final class AdministrationService
{
    private EngineContext engine;
    private ProtocolMessageRegistry registry;
    private AdminConnection[ulong] connections;
    private QueuedAdmin[] queued;
    private PendingSave pendingSave;
    private AdminAuditRecord[] auditLog;
    private sulfur_runtime_hook hook;
    private bool delegate() gameplayAdmissionOpen;
    private void delegate(bool open) setGameplayAdmission;
    private void delegate() requestShutdown;
    private ulong configuredTickNanoseconds;
    private void delegate(ulong connection, immutable(ubyte)[] frame) sender;
    private void delegate(ulong connection, string diagnostic) closer;

    this(EngineContext context)
    {
        engine = context;
        registry = new ProtocolMessageRegistry();
        registerAdminMessages(registry);
    }

    void bindTransport(void delegate(ulong, immutable(ubyte)[]) send,
        void delegate(ulong, string) closeConnection)
    {
        sender = send;
        closer = closeConnection;
    }

    void bindGameplayAdmission(bool delegate() open, void delegate(bool open) set)
    {
        gameplayAdmissionOpen = open;
        setGameplayAdmission = set;
    }

    void bindShutdown(void delegate() request)
    {
        requestShutdown = request;
    }

    void setConfiguredTickNanoseconds(ulong value)
    {
        configuredTickNanoseconds = value;
    }

    const(AdminAuditRecord)[] audits() const
    {
        return auditLog;
    }

    sulfur_status install()
    {
        if (hook != 0)
        {
            return SULFUR_STATUS_SUCCESS;
        }
        return engine.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, 0, &onTick, cast(void*) this, &hook);
    }

    void close()
    {
        if (hook != 0 && engine !is null && !engine.isDestroyed())
        {
            cast(void) engine.removeRuntimeHook(hook);
        }
        hook = 0;
        connections = null;
        queued = null;
    }

    void connectionOpened(ulong connection)
    {
        if ((connection in connections) !is null)
        {
            return;
        }
        auto created = new AdminConnection();
        created.id = connection;
        connections[connection] = created;
    }

    void connectionClosed(ulong connection)
    {
        connections.remove(connection);
        QueuedAdmin[] kept;
        foreach (item; queued)
        {
            if (item.connection != connection)
            {
                kept ~= item;
            }
        }
        queued = kept;
        if (pendingSave.active && pendingSave.connection == connection)
        {
            pendingSave = PendingSave.init;
        }
    }

    void receive(ulong connection, const(ubyte)[] frameBody)
    {
        AdminConnection* session = connection in connections;
        if (session is null)
        {
            return;
        }
        ProtocolMessage message;
        ProtocolMessageType type;
        auto budgets = resolveSerializationBudgets(engine.configuration());
        ProtocolStatus decoded = decodeProtocolFrame(frameBody, message,
            budgets.remote(SerializationWorkload.messages));
        if (decoded != ProtocolStatus.success || registry.check(message, type) != ProtocolStatus.success)
        {
            audit((*session).principal, "", "", "rejected", "malformed administration frame");
            reject(connection, "malformed administration frame");
            return;
        }
        if (!(*session).authenticated)
        {
            if (message.type != adminHelloMessage)
            {
                reject(connection, "the first message must be hello");
                return;
            }
            authenticate(*session, message);
            return;
        }
        if (message.type == adminGoodbyeMessage)
        {
            closeConnection(connection, "goodbye");
            return;
        }
        if (message.type != adminRequestMessage)
        {
            reject(connection, "unexpected administration message");
            return;
        }
        acceptRequest(*session, message);
    }

    void executeQueued()
    {
        completePendingSave();
        QueuedAdmin[] batch = queued;
        queued = null;
        foreach (item; batch)
        {
            if ((item.connection in connections) is null)
            {
                continue;
            }
            AdminReply reply = perform(item.operation, item.parameters, item.principal);
            reply.requestId = item.requestId;
            audit(item.principal, item.operation, resourceText(item.parameters),
                adminStatusText(reply.status), reply.diagnostic, item.requestId);
            sendReply(item.connection, reply);
            if (item.operation == "shutdown" && reply.status == AdminStatus.accepted &&
                requestShutdown !is null)
            {
                requestShutdown();
            }
        }
    }

    private void authenticate(AdminConnection session, const ProtocolMessage message)
    {
        string compatibility = adminCompatibilityFailure(message.payload);
        if (compatibility !is null)
        {
            audit(propMapString(message.payload, "principal"), "hello", "", "rejected", compatibility);
            reject(session.id, compatibility);
            return;
        }
        PropertyValue secret;
        if (!propMapGet(message.payload, "secret", secret) || secret.kind != PropertyValueKind.bytes)
        {
            reject(session.id, "hello is missing a credential");
            return;
        }
        ParticipantCredential credential;
        credential.scheme = propMapString(message.payload, "scheme");
        credential.principal = propMapString(message.payload, "principal");
        credential.secret = secret.bytesValue;
        AuthenticationResult result;
        ParticipantStatus status = engine.participants().checkCredential(credential, result);
        credential.secret = null;
        if (status != ParticipantStatus.success || result.outcome != AuthenticationOutcome.accepted)
        {
            string diagnostic = result.diagnostic.length != 0 ? result.diagnostic : "authentication was rejected";
            audit(credential.principal, "hello", "", "denied", diagnostic);
            reject(session.id, diagnostic);
            return;
        }
        session.authenticated = true;
        session.principal = result.principal;
        session.displayName = propMapString(message.payload, "displayName");
        session.permissions = result.permissions.dup;
        audit(session.principal, "hello", "", "success", null);
        ProtocolMessage welcome;
        welcome.type = adminWelcomeMessage;
        welcome.schemaVersion = adminProtocolVersion;
        PropertyValue[] permissions;
        foreach (permission; session.permissions)
        {
            permissions ~= propString(permission);
        }
        welcome.payload = propMap([
            PropertyMapEntry("principal", propString(session.principal)),
            PropertyMapEntry("permissions", propArray(permissions)),
            PropertyMapEntry("engineVersion", propString(engineVersionText())),
            PropertyMapEntry("instance", propUint(engine.id())),
        ]);
        send(session.id, welcome);
    }

    private void acceptRequest(AdminConnection session, const ProtocolMessage message)
    {
        string requestId = propMapString(message.payload, "requestId");
        string operation = propMapString(message.payload, "operation");
        PropertyValue schema;
        PropertyValue parameters;
        if (!validAdminRequestId(requestId) || adminOperationPermission(operation) is null ||
            !propMapGet(message.payload, "schemaVersion", schema) ||
            schema.kind != PropertyValueKind.unsignedInteger ||
            schema.unsignedValue != adminProtocolVersion ||
            !propMapGet(message.payload, "parameters", parameters) ||
            parameters.kind != PropertyValueKind.map)
        {
            AdminReply reply;
            reply.requestId = requestId;
            reply.status = AdminStatus.invalid;
            reply.diagnostic = "the request is missing an identifier, operation, schema version, or parameters";
            audit(session.principal, operation, "", adminStatusText(reply.status), reply.diagnostic,
                requestId);
            sendReply(session.id, reply);
            return;
        }
        string permission = adminOperationPermission(operation);
        if (!adminPermissionAllows(session.permissions, permission))
        {
            AdminReply reply;
            reply.requestId = requestId;
            reply.status = AdminStatus.denied;
            reply.diagnostic = "permission " ~ permission ~ " is required";
            audit(session.principal, operation, resourceText(parameters), "denied", reply.diagnostic,
                requestId);
            sendReply(session.id, reply);
            return;
        }
        if (adminOperationRequiresConfirmation(operation) && !adminParameterBool(parameters, "confirm"))
        {
            AdminReply reply;
            reply.requestId = requestId;
            reply.status = AdminStatus.confirmationRequired;
            reply.diagnostic = "this operation requires confirmation";
            audit(session.principal, operation, resourceText(parameters),
                adminStatusText(reply.status), reply.diagnostic, requestId);
            sendReply(session.id, reply);
            return;
        }
        if (adminOperationMutates(operation))
        {
            queued ~= QueuedAdmin(session.id, requestId, operation, parameters, session.principal,
                session.permissions.dup);
            return;
        }
        AdminReply reply = perform(operation, parameters, session.principal);
        reply.requestId = requestId;
        audit(session.principal, operation, resourceText(parameters), adminStatusText(reply.status),
            reply.diagnostic, requestId);
        sendReply(session.id, reply);
    }

    private AdminReply perform(string operation, PropertyValue parameters, string principal)
    {
        switch (operation)
        {
        case "status": return statusReply();
        case "module.list": return moduleList(parameters);
        case "package.list": return packageList(parameters);
        case "participant.list": return participantList(parameters);
        case "participant.inspect": return participantInspect(parameters);
        case "participant.disconnect": return participantDisconnect(parameters);
        case "admission.status": return admissionStatus();
        case "admission.open": return setAdmission(true);
        case "admission.close": return setAdmission(false);
        case "domain.list": return domainList(parameters);
        case "domain.inspect": return domainInspect(parameters);
        case "domain.start": return domainTransition(parameters, "start");
        case "domain.pause": return domainTransition(parameters, "pause");
        case "domain.resume": return domainTransition(parameters, "resume");
        case "domain.stop": return domainTransition(parameters, "stop");
        case "domain.timeScale": return domainTimeScale(parameters);
        case "session.status": return sessionStatus();
        case "session.new": return sessionCall(engine.session().startNewGame());
        case "session.pause": return sessionCall(engine.session().pauseGameplay());
        case "session.resume": return sessionCall(engine.session().resumeGameplay());
        case "session.end": return sessionCall(engine.session().endSession());
        case "session.continue": return sessionCall(engine.session().continueLatestGame());
        case "save.list": return saveList(parameters);
        case "save.inspect": return saveInspect(parameters);
        case "save.create": return saveCreate(parameters, principal);
        case "save.restore": return saveRestore(parameters);
        case "configuration.list": return configurationList(parameters);
        case "configuration.inspect": return configurationInspect(parameters);
        case "shutdown": return shutdownReply();
        default:
            AdminReply reply;
            reply.status = AdminStatus.invalid;
            reply.diagnostic = "unknown operation";
            return reply;
        }
    }

    private AdminReply statusReply()
    {
        PropertyMapEntry[] entries;
        entries ~= PropertyMapEntry("engineVersion", adminAvailable(propString(engineVersionText())));
        entries ~= PropertyMapEntry("sulfurVersion", adminUnavailable("Sulfur does not expose a version query"));
        entries ~= PropertyMapEntry("instance", adminAvailable(propUint(engine.id())));
        if (engine.configuration().hasManifest())
        {
            auto manifest = engine.configuration().manifest();
            entries ~= PropertyMapEntry("game", adminAvailable(propString(manifest.identifier ~ " " ~
                manifest.gameVersion.major.to!string ~ "." ~ manifest.gameVersion.minor.to!string ~ "." ~
                manifest.gameVersion.patch.to!string)));
        }
        else
        {
            entries ~= PropertyMapEntry("game", adminUnavailable("no game manifest is bound"));
        }
        entries ~= PropertyMapEntry("uptime", adminUnavailable("the runtime does not expose elapsed uptime"));
        entries ~= PropertyMapEntry("session", adminAvailable(propString(engine.session().state().to!string)));
        entries ~= PropertyMapEntry("executionMode",
            adminAvailable(propString(engine.executionMode().to!string)));
        entries ~= configuredTickNanoseconds == 0
            ? PropertyMapEntry("configuredTickNanoseconds", adminUnavailable("tick interval was not provided"))
            : PropertyMapEntry("configuredTickNanoseconds", adminAvailable(propUint(configuredTickNanoseconds)));
        entries ~= PropertyMapEntry("measuredTickNanoseconds",
            adminUnavailable("the runtime does not expose a measured tick interval"));
        double frames;
        if (engine.frameRateLimit(frames) == SULFUR_STATUS_SUCCESS)
        {
            entries ~= PropertyMapEntry("frameRateLimit", adminAvailable(propString(frames.to!string)));
        }
        else
        {
            entries ~= PropertyMapEntry("frameRateLimit", adminUnavailable("frame rate limit is not available"));
        }
        entries ~= PropertyMapEntry("domains", adminAvailable(propUint(engine.domains().enumerate().length)));
        entries ~= PropertyMapEntry("participants",
            adminAvailable(propUint(engine.participants().count(ParticipantState.joined))));
        entries ~= PropertyMapEntry("admission", admissionValue());
        entries ~= PropertyMapEntry("pendingPersistence",
            adminAvailable(propUint(engine.persistence().pendingAsyncOperations())));
        entries ~= PropertyMapEntry("resourceCache",
            adminUnavailable("the resource cache does not expose statistics"));
        entries ~= PropertyMapEntry("scheduler",
            adminUnavailable("the scheduler does not expose statistics"));
        AdminReply reply;
        reply.status = AdminStatus.success;
        reply.result = propMap(entries);
        return reply;
    }

    private PropertyValue admissionValue()
    {
        bool listening = setGameplayAdmission !is null;
        bool open = listening && gameplayAdmissionOpen !is null && gameplayAdmissionOpen();
        return propMap([
            PropertyMapEntry("gameplayListening", propBool(listening)),
            PropertyMapEntry("accepting", propBool(open)),
        ]);
    }

    private AdminReply moduleList(PropertyValue parameters)
    {
        string[] names = engine.modules().activeModuleIdentifiers();
        size_t total;
        string[] page = adminPage(names, parameters, total);
        PropertyValue[] items;
        foreach (name; page)
        {
            ModuleDescriptor descriptor;
            PropertyValue[] capabilities;
            if (engine.modules().lookup(name, descriptor))
            {
                foreach (capability; descriptor.providedCapabilities)
                {
                    capabilities ~= propString(capability);
                }
            }
            items ~= propMap([
                PropertyMapEntry("module", propString(name)),
                PropertyMapEntry("capabilities", propArray(capabilities)),
            ]);
        }
        return pageReply(items, total);
    }

    private AdminReply packageList(PropertyValue parameters)
    {
        auto packages = engine.packages().activePackages();
        size_t total;
        auto page = adminPage(packages, parameters, total);
        PropertyValue[] items;
        foreach (ref record; page)
        {
            items ~= propMap([
                PropertyMapEntry("package", propString(record.manifest.identifier)),
                PropertyMapEntry("version", propString(record.manifest.gameVersion.major.to!string ~ "." ~
                    record.manifest.gameVersion.minor.to!string ~ "." ~
                    record.manifest.gameVersion.patch.to!string)),
            ]);
        }
        return pageReply(items, total);
    }

    private AdminReply participantList(PropertyValue parameters)
    {
        ParticipantInfo[] all = engine.participants().participants();
        size_t total;
        ParticipantInfo[] page = adminPage(all, parameters, total);
        PropertyValue[] items;
        foreach (ref info; page)
        {
            items ~= participantValue(info);
        }
        return pageReply(items, total);
    }

    private AdminReply participantInspect(PropertyValue parameters)
    {
        ParticipantInfo info;
        AdminReply reply;
        if (!findParticipant(parameters, info, reply))
        {
            return reply;
        }
        reply.status = AdminStatus.success;
        reply.result = participantValue(info);
        return reply;
    }

    private AdminReply participantDisconnect(PropertyValue parameters)
    {
        ParticipantInfo info;
        AdminReply reply;
        if (!findParticipant(parameters, info, reply))
        {
            return reply;
        }
        string reason = adminParameterString(parameters, "reason");
        ParticipantStatus status = engine.participants().beginDisconnect(info.id,
            ParticipantDisconnectReason.removed);
        if (status != ParticipantStatus.success && status != ParticipantStatus.invalidState)
        {
            reply.status = AdminStatus.failed;
            reply.diagnostic = status.to!string;
            return reply;
        }
        ParticipantInfo current;
        if (engine.participants().find(info.id, current) &&
            current.state == ParticipantState.disconnecting)
        {
            cast(void) engine.participants().completeDisconnect(info.id);
        }
        engine.participants().find(info.id, current);
        reply.status = current.disconnectReason == ParticipantDisconnectReason.removed
            ? AdminStatus.success : AdminStatus.failed;
        reply.diagnostic = reason;
        reply.result = participantValue(current);
        return reply;
    }

    private AdminReply admissionStatus()
    {
        AdminReply reply;
        reply.status = AdminStatus.success;
        reply.result = admissionValue();
        return reply;
    }

    private AdminReply setAdmission(bool open)
    {
        AdminReply reply;
        if (setGameplayAdmission is null)
        {
            reply.status = AdminStatus.unavailable;
            reply.diagnostic = "remote gameplay is not being served";
            reply.result = admissionValue();
            return reply;
        }
        setGameplayAdmission(open);
        reply.status = AdminStatus.success;
        reply.result = admissionValue();
        return reply;
    }

    private AdminReply domainList(PropertyValue parameters)
    {
        Domain[] domains = engine.domains().enumerate();
        size_t total;
        Domain[] page = adminPage(domains, parameters, total);
        PropertyValue[] items;
        foreach (domain; page)
        {
            items ~= propMap([
                PropertyMapEntry("id", propString(domain.identifier())),
                PropertyMapEntry("state", propString(domain.state().to!string)),
            ]);
        }
        return pageReply(items, total);
    }

    private AdminReply domainInspect(PropertyValue parameters)
    {
        Domain domain;
        AdminReply reply;
        if (!findDomain(parameters, domain, reply))
        {
            return reply;
        }
        auto config = domain.config();
        size_t members;
        foreach (info; engine.participants().participants())
        {
            if (engine.membership().isMember(info.id, domain.identifier()))
            {
                ++members;
            }
        }
        reply.status = AdminStatus.success;
        reply.result = propMap([
            PropertyMapEntry("id", propString(domain.identifier())),
            PropertyMapEntry("stableId", propUint(domain.id())),
            PropertyMapEntry("state", propString(domain.state().to!string)),
            PropertyMapEntry("timeScale", propString(domain.timeScale().to!string)),
            PropertyMapEntry("simulationNanoseconds", propUint(domain.elapsedSimulationNanoseconds())),
            PropertyMapEntry("stepMode", propString(config.stepMode.to!string)),
            PropertyMapEntry("fixedDeltaNanoseconds", propUint(config.fixedDeltaNanoseconds)),
            PropertyMapEntry("updateIntervalNanoseconds", propUint(config.updateIntervalNanoseconds)),
            PropertyMapEntry("entities", propUint(domain.entities().count())),
            PropertyMapEntry("componentPools", propUint(domain.components().poolCount())),
            PropertyMapEntry("members", propUint(members)),
        ]);
        return reply;
    }

    private AdminReply domainTransition(PropertyValue parameters, string action)
    {
        Domain domain;
        AdminReply reply;
        if (!findDomain(parameters, domain, reply))
        {
            return reply;
        }
        DomainStatus status;
        switch (action)
        {
        case "start": status = domain.start(); break;
        case "pause": status = domain.pause(); break;
        case "resume": status = domain.resume(); break;
        case "stop": status = domain.stop(); break;
        default:
            reply.status = AdminStatus.invalid;
            return reply;
        }
        reply.status = status == DomainStatus.success ? AdminStatus.success : AdminStatus.failed;
        reply.diagnostic = status == DomainStatus.success ? null : status.to!string;
        reply.result = propMap([
            PropertyMapEntry("id", propString(domain.identifier())),
            PropertyMapEntry("state", propString(domain.state().to!string)),
        ]);
        return reply;
    }

    private AdminReply domainTimeScale(PropertyValue parameters)
    {
        Domain domain;
        AdminReply reply;
        if (!findDomain(parameters, domain, reply))
        {
            return reply;
        }
        double scale;
        if (!adminParameterFloat(parameters, "value", scale))
        {
            reply.status = AdminStatus.invalid;
            reply.diagnostic = "time scale needs a numeric value";
            return reply;
        }
        DomainStatus status = domain.setTimeScale(scale);
        reply.status = status == DomainStatus.success ? AdminStatus.success : AdminStatus.failed;
        reply.diagnostic = status == DomainStatus.success ? null : status.to!string;
        reply.result = propMap([
            PropertyMapEntry("id", propString(domain.identifier())),
            PropertyMapEntry("timeScale", propString(domain.timeScale().to!string)),
        ]);
        return reply;
    }

    private AdminReply sessionStatus()
    {
        AdminReply reply;
        reply.status = AdminStatus.success;
        reply.result = propMap([
            PropertyMapEntry("state", propString(engine.session().state().to!string)),
            PropertyMapEntry("exitRequested", propBool(engine.session().exitRequested())),
        ]);
        return reply;
    }

    private AdminReply sessionCall(SessionResult result)
    {
        AdminReply reply;
        reply.status = result.ok() ? AdminStatus.success : AdminStatus.failed;
        reply.diagnostic = result.error;
        reply.result = propMap([
            PropertyMapEntry("state", propString(result.state.to!string)),
            PropertyMapEntry("status", propString(result.status.to!string)),
        ]);
        return reply;
    }

    private AdminReply saveList(PropertyValue parameters)
    {
        string scopeId = adminParameterString(parameters, "scope");
        AdminReply reply;
        if (scopeId.length == 0)
        {
            auto scopes = engine.persistence().enumerateScopes();
            size_t total;
            auto page = adminPage(scopes, parameters, total);
            PropertyValue[] items;
            foreach (ref definition; page)
            {
                items ~= propString(definition.identifier);
            }
            return pageReply(items, total);
        }
        PersistenceRecordMetadata[] saves;
        string error;
        PersistenceStatus status = engine.persistence().listSaves(scopeId, saves, error);
        if (status != PersistenceStatus.success)
        {
            reply.status = AdminStatus.failed;
            reply.diagnostic = error.length != 0 ? error : status.to!string;
            return reply;
        }
        size_t total;
        auto page = adminPage(saves, parameters, total);
        PropertyValue[] items;
        foreach (ref save; page)
        {
            items ~= saveValue(save);
        }
        return pageReply(items, total);
    }

    private AdminReply saveInspect(PropertyValue parameters)
    {
        string scopeId = adminParameterString(parameters, "scope");
        string saveId = adminParameterString(parameters, "save");
        AdminReply reply;
        PersistenceRecordMetadata[] saves;
        string error;
        PersistenceStatus status = engine.persistence().listSaves(scopeId, saves, error);
        if (status != PersistenceStatus.success)
        {
            reply.status = AdminStatus.failed;
            reply.diagnostic = error.length != 0 ? error : status.to!string;
            return reply;
        }
        foreach (ref save; saves)
        {
            if (save.saveIdentifier == saveId)
            {
                reply.status = AdminStatus.success;
                reply.result = saveValue(save);
                return reply;
            }
        }
        reply.status = AdminStatus.failed;
        reply.diagnostic = "save was not found";
        return reply;
    }

    private AdminReply saveCreate(PropertyValue parameters, string principal)
    {
        string scopeId = adminParameterString(parameters, "scope");
        string saveId = adminParameterString(parameters, "save");
        AdminReply reply;
        if (pendingSave.active)
        {
            reply.status = AdminStatus.unavailable;
            reply.diagnostic = "another administrative save is still pending";
            return reply;
        }
        PersistenceResult result = engine.persistence().saveScopesAtomic([scopeId], saveId, "save", saveId);
        if (result.status == PersistenceStatus.busy)
        {
            pendingSave.active = true;
            pendingSave.scopeId = scopeId;
            pendingSave.principal = principal;
            reply.status = AdminStatus.accepted;
            reply.diagnostic = "save accepted; it is not persisted until completion";
            reply.result = propMap([
                PropertyMapEntry("scope", propString(scopeId)),
                PropertyMapEntry("save", propString(saveId)),
            ]);
            return reply;
        }
        reply.status = result.ok() ? AdminStatus.success : AdminStatus.failed;
        reply.diagnostic = result.ok() ? null : result.error;
        reply.result = propMap([
            PropertyMapEntry("scope", propString(scopeId)),
            PropertyMapEntry("save", propString(saveId)),
            PropertyMapEntry("persisted", propBool(result.ok())),
        ]);
        return reply;
    }

    private AdminReply saveRestore(PropertyValue parameters)
    {
        string scopeId = adminParameterString(parameters, "scope");
        string saveId = adminParameterString(parameters, "save");
        AdminReply reply;
        import bluelava.core.persistence_model : PersistenceScopeDefinition;
        PersistenceScopeDefinition definition;
        if (!engine.persistence().lookupScope(scopeId, definition))
        {
            reply.status = AdminStatus.failed;
            reply.diagnostic = "unknown persistence scope";
            return reply;
        }
        return sessionCall(engine.session().loadGame(saveId));
    }

    private AdminReply configurationList(PropertyValue parameters)
    {
        string[] identifiers = engine.configuration().settingIdentifiers();
        size_t total;
        string[] page = adminPage(identifiers, parameters, total);
        PropertyValue[] items;
        foreach (identifier; page)
        {
            items ~= configurationValue(identifier, false);
        }
        return pageReply(items, total);
    }

    private AdminReply configurationInspect(PropertyValue parameters)
    {
        string key = adminParameterString(parameters, "key");
        AdminReply reply;
        import bluelava.core.configuration : ConfigurationSettingPolicy;
        ConfigurationSettingPolicy policy;
        if (key.length == 0 || !engine.configuration().lookupPolicy(key, policy))
        {
            reply.status = AdminStatus.invalid;
            reply.diagnostic = "unknown setting";
            return reply;
        }
        reply.status = AdminStatus.success;
        reply.result = configurationValue(key, true);
        return reply;
    }

    private AdminReply shutdownReply()
    {
        AdminReply reply;
        reply.status = AdminStatus.accepted;
        reply.diagnostic = "shutdown requested; this acknowledgement is not completion";
        reply.result = propMap([PropertyMapEntry("requested", propBool(true))]);
        return reply;
    }

    private void completePendingSave()
    {
        if (!pendingSave.active)
        {
            return;
        }
        cast(void) engine.persistence().pollCompletedAsync();
        if (engine.persistence().pendingAsyncOperations() != 0)
        {
            return;
        }
        PersistenceStatus status = engine.persistence().lastStatus(pendingSave.scopeId);
        AdminReply reply;
        reply.requestId = pendingSave.requestId;
        reply.completion = true;
        reply.status = status == PersistenceStatus.success ? AdminStatus.success : AdminStatus.failed;
        reply.diagnostic = status == PersistenceStatus.success ? null :
            engine.persistence().lastError(pendingSave.scopeId);
        reply.result = propMap([
            PropertyMapEntry("persisted", propBool(reply.status == AdminStatus.success)),
        ]);
        audit(pendingSave.principal, "save.create", pendingSave.scopeId, adminStatusText(reply.status),
            reply.diagnostic);
        ulong connection = pendingSave.connection;
        pendingSave = PendingSave.init;
        sendReply(connection, reply);
    }

    private PropertyValue configurationValue(string identifier, bool includeDescription)
    {
        import bluelava.core.configuration : ConfigurationSettingPolicy, SettingRuntimeState;
        ConfigurationSettingPolicy policy;
        cast(void) engine.configuration().lookupPolicy(identifier, policy);
        bool hidden = adminSettingIsConfidential(identifier, policy.confidential);
        SettingRuntimeState state;
        cast(void) engine.configuration().settingState(identifier, state);
        PropertyMapEntry[] entries;
        entries ~= PropertyMapEntry("key", propString(identifier));
        entries ~= PropertyMapEntry("scope", propString(state.winningScope.to!string));
        entries ~= PropertyMapEntry("redacted", propBool(hidden));
        if (!hidden && state.effective.kind != PropertyValueKind.unsupported)
        {
            entries ~= PropertyMapEntry("value", state.effective);
        }
        if (includeDescription && !hidden)
        {
            entries ~= PropertyMapEntry("description", propString(policy.description));
        }
        return propMap(entries);
    }

    private PropertyValue participantValue(const ParticipantInfo info)
    {
        PropertyValue[] permissions;
        foreach (permission; info.permissions)
        {
            permissions ~= propString(permission);
        }
        PropertyValue[] domains;
        foreach (domain; engine.membership().domainsOf(info.id))
        {
            domains ~= propString(domain);
        }
        PropertyValue[] controlled;
        foreach (entity; engine.entityControl().controlledBy(info.id))
        {
            controlled ~= propString(entity.domainName ~ "#" ~ entity.entityIdentifier.to!string);
        }
        return propMap([
            PropertyMapEntry("id", propUint(info.id.value)),
            PropertyMapEntry("principal", propString(info.principal)),
            PropertyMapEntry("displayName", propString(info.displayName)),
            PropertyMapEntry("kind", propString(info.kind.to!string)),
            PropertyMapEntry("state", propString(info.state.to!string)),
            PropertyMapEntry("permissions", propArray(permissions)),
            PropertyMapEntry("domains", propArray(domains)),
            PropertyMapEntry("controlledEntities", propArray(controlled)),
            PropertyMapEntry("awaitingReconnection", propBool(engine.participants().awaitingReconnection(info.id))),
            PropertyMapEntry("administrative", propBool(info.administrative)),
            PropertyMapEntry("disconnectReason", propString(info.disconnectReason.to!string)),
        ]);
    }

    private PropertyValue saveValue(const PersistenceRecordMetadata save)
    {
        return propMap([
            PropertyMapEntry("scope", propString(save.scopeIdentifier)),
            PropertyMapEntry("save", propString(save.saveIdentifier)),
            PropertyMapEntry("displayName", propString(save.displayName)),
            PropertyMapEntry("category", propString(save.category)),
            PropertyMapEntry("complete", propBool(save.complete)),
            PropertyMapEntry("sequence", propUint(save.sequenceNumber)),
            PropertyMapEntry("game", propString(save.gameIdentifier)),
        ]);
    }

    private bool findParticipant(PropertyValue parameters, out ParticipantInfo info, out AdminReply reply)
    {
        ulong id = adminParameterUint(parameters, "id", 0);
        if (id == 0 || !engine.participants().find(ParticipantId(id), info))
        {
            reply.status = AdminStatus.failed;
            reply.diagnostic = "participant was not found";
            return false;
        }
        return true;
    }

    private bool findDomain(PropertyValue parameters, out Domain domain, out AdminReply reply)
    {
        string id = adminParameterString(parameters, "id");
        if (engine.domains().lookup(id, domain))
        {
            return true;
        }
        try
        {
            ulong stable = id.to!ulong;
            foreach (candidate; engine.domains().enumerate())
            {
                if (candidate.id() == stable)
                {
                    domain = candidate;
                    return true;
                }
            }
        }
        catch (Exception)
        {
        }
        reply.status = AdminStatus.failed;
        reply.diagnostic = "domain was not found";
        return false;
    }

    private AdminReply pageReply(PropertyValue[] items, size_t total)
    {
        AdminReply reply;
        reply.status = AdminStatus.success;
        reply.result = propMap([
            PropertyMapEntry("total", propUint(total)),
            PropertyMapEntry("items", propArray(items)),
        ]);
        return reply;
    }

    private void sendReply(ulong connection, AdminReply reply)
    {
        if (reply.result.kind != PropertyValueKind.map)
        {
            reply.result = propMap(null);
        }
        if (pendingSave.active && pendingSave.requestId.length == 0 &&
            reply.status == AdminStatus.accepted)
        {
            pendingSave.requestId = reply.requestId;
            pendingSave.connection = connection;
        }
        send(connection, adminReplyMessage(reply));
    }

    private void send(ulong connection, const ProtocolMessage message)
    {
        if (sender is null)
        {
            return;
        }
        immutable(ubyte)[] frame;
        if (encodeProtocolFrame(message, frame, defaultMaximumFrameBytes,
            resolveSerializationBudgets(engine.configuration()).local(SerializationWorkload.messages)) !=
            ProtocolStatus.success)
        {
            return;
        }
        sender(connection, frame);
    }

    private void reject(ulong connection, string diagnostic)
    {
        ProtocolMessage message;
        message.type = adminRejectMessage;
        message.schemaVersion = adminProtocolVersion;
        message.payload = propMap([PropertyMapEntry("diagnostic", propString(diagnostic))]);
        send(connection, message);
        closeConnection(connection, diagnostic);
    }

    private void closeConnection(ulong connection, string diagnostic)
    {
        if (closer !is null)
        {
            closer(connection, diagnostic);
        }
    }

    private void audit(string principal, string operation, string resources, string outcome,
        string diagnostic, string requestId = null)
    {
        AdminAuditRecord record;
        record.timestamp = Clock.currTime().toUnixTime();
        record.principal = principal;
        record.operation = operation;
        record.resources = resources;
        record.requestId = requestId;
        record.outcome = outcome;
        record.diagnostic = diagnostic.length > 200 ? diagnostic[0 .. 200] : diagnostic;
        auditLog ~= record;
        if (auditLog.length > 64)
        {
            auditLog = auditLog[$ - 64 .. $];
        }
        stderr.writeln("bluelava.admin audit principal=", record.principal, " operation=", record.operation,
            " request=", record.requestId, " resources=", record.resources, " outcome=", record.outcome,
            " diagnostic=", record.diagnostic);
    }

    private static string resourceText(const PropertyValue parameters)
    {
        string id = adminParameterString(parameters, "id");
        if (id.length == 0)
        {
            ulong numeric = adminParameterUint(parameters, "id", 0);
            if (numeric != 0)
            {
                id = numeric.to!string;
            }
        }
        string scopeId = adminParameterString(parameters, "scope");
        string save = adminParameterString(parameters, "save");
        string key = adminParameterString(parameters, "key");
        string text = id;
        if (scopeId.length != 0)
        {
            text ~= (text.length != 0 ? " " : "") ~ scopeId;
        }
        if (save.length != 0)
        {
            text ~= " " ~ save;
        }
        if (key.length != 0)
        {
            text ~= (text.length != 0 ? " " : "") ~ key;
        }
        return text;
    }

    private static string engineVersionText()
    {
        return BlueLavaEngineVersion.major.to!string ~ "." ~ BlueLavaEngineVersion.minor.to!string ~ "." ~
            BlueLavaEngineVersion.patch.to!string;
    }

    private extern(C) static sulfur_status onTick(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* frame, void* user)
    {
        (cast(void) runtime);
        (cast(void) frame);
        try
        {
            (cast(AdministrationService) user).executeQueued();
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln("bluelava.admin: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }
}

bool administrationEnabled(EngineContext context)
{
    PropertyValue value;
    return context !is null && context.configuration().get(settingAdminEnabled, value) &&
        value.kind == PropertyValueKind.boolean && value.booleanValue;
}

string administrationRoute(EngineContext context)
{
    PropertyValue value;
    if (context.configuration().get(settingAdminRoute, value) && value.kind == PropertyValueKind.string &&
        value.stringValue.length != 0)
    {
        return value.stringValue;
    }
    return "/admin";
}

string administrationListen(EngineContext context)
{
    PropertyValue value;
    if (context.configuration().get(settingAdminListen, value) && value.kind == PropertyValueKind.string)
    {
        return value.stringValue;
    }
    return null;
}
