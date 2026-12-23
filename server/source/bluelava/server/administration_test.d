// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.server.administration_test;

import bluelava.admin.client : AdminClient, AdminClientState, AdminFrameTransport;
import bluelava.admin.output : formatProperty;
import bluelava.admin.protocol : AdminReply, AdminStatus, adminOperationPermission, adminStatusPermission;
import bluelava.application.multiplayer : AuthorityService;
import bluelava.core.authentication : DeploymentTokenAuthenticator, DeploymentTokenGrant, ParticipantCredential;
import bluelava.core.configuration : ConfigurationEntry, ConfigurationLayer, ConfigurationScope,
    ConfigurationSettingPolicy, settingAdminEnabled;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainConfig, DomainLifecycleState, DomainStatus, DomainStepMode;
import bluelava.core.manifest : GameManifest, ManifestStatus;
import bluelava.core.participant : ParticipantDisconnectReason, ParticipantInfo, ParticipantState,
    ParticipantStatus;
import bluelava.core.persistence_model : propBool, propMap, propMapGet, propString, propUint;
import bluelava.core.protocol : ProtocolClient, ProtocolClientState, ProtocolHost, ProtocolIdentity,
    ProtocolStatus, defaultMaximumFrameBytes, ProtocolFrameReader;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, validIdentifier;
import bluelava.modules.network.api;
import bluelava.modules.network.events : networkEventType;
import bluelava.modules.network.participants : NetworkParticipantBridge;
import bluelava.modules.network.testing : InMemoryNetwork;
import bluelava.server.administration : AdministrationService, administrationEnabled;
import bluelava.server.administration_network : AdminNetworkBridge;
import bluelava.sulfur.native;
import std.algorithm.searching : canFind, startsWith;
import std.conv : to;

private ubyte[32] tokenDigest(string token)
{
    sulfur_sha256_digest digest;
    auto bytes = cast(const(ubyte)[]) token;
    assert(sulfur_sha256_single(bytes.ptr, bytes.length, &digest) == SULFUR_STATUS_SUCCESS);
    return digest.bytes;
}

private final class AdminMemoryLink : AdminFrameTransport
{
    private EngineContext engine;
    private NetworkCapability network;
    private AdminClient client;
    private NetworkPeer peer;
    private NetworkEndpoint endpoint;
    private NetworkSession session;
    private NetworkStream control;
    private ProtocolFrameReader reader;
    private ubyte[] unsent;
    private bool closing;
    private sulfur_event_subscription subscription;

    this(EngineContext context, NetworkCapability capability, AdminClient administration, NetworkPeer remote)
    {
        engine = context;
        network = capability;
        client = administration;
        peer = remote;
        reader = ProtocolFrameReader(defaultMaximumFrameBytes);
    }

    ProtocolStatus openLink()
    {
        if (subscription == 0 && engine.registerEvent(&networkEventType, 0, &onNetworkEvent,
            cast(void*) this, &subscription) != SULFUR_STATUS_SUCCESS)
        {
            return ProtocolStatus.transportFailed;
        }
        if (endpoint.value == 0)
        {
            NetworkEndpointConfig config;
            config.bindAddress = "127.0.0.1";
            string diagnostic;
            if (network.createEndpoint(config, endpoint, diagnostic) != NetworkStatus.success)
            {
                return ProtocolStatus.transportFailed;
            }
        }
        string diagnostic;
        if (network.connect(endpoint, peer, session, diagnostic) != NetworkStatus.success)
        {
            return ProtocolStatus.transportFailed;
        }
        return ProtocolStatus.success;
    }

    void closeLink()
    {
        if (session.value != 0)
        {
            closing = true;
            cast(void) network.closeSession(session, 0, "closed");
            session = NetworkSession.init;
        }
        if (subscription != 0 && !engine.isDestroyed())
        {
            cast(void) engine.unregisterEvent(subscription);
            subscription = 0;
        }
    }

    override ProtocolStatus send(const(ubyte)[] frame)
    {
        if (control.value == 0 || closing)
        {
            return ProtocolStatus.notConnected;
        }
        unsent ~= frame;
        size_t written;
        if (network.writeStream(control, unsent, written) != NetworkStatus.success)
        {
            return ProtocolStatus.transportFailed;
        }
        unsent = unsent[written .. $];
        return ProtocolStatus.success;
    }

    override void close()
    {
        closing = true;
    }

    private void opened()
    {
        if (network.openStream(session, NetworkDirection.bidirectional, control) != NetworkStatus.success)
        {
            return;
        }
        client.connect(this, storedCredential, storedName);
    }

    ParticipantCredential storedCredential;
    string storedName;

    private void readControl()
    {
        ubyte[4096] buffer;
        while (true)
        {
            size_t count;
            NetworkStatus status = network.readStream(control, buffer[], count);
            if (status == NetworkStatus.wouldBlock)
            {
                break;
            }
            if (status != NetworkStatus.success || count == 0)
            {
                client.transportClosed("closed");
                return;
            }
            reader.append(buffer[0 .. count]);
        }
        while (true)
        {
            immutable(ubyte)[] body;
            if (reader.next(body) != ProtocolStatus.success)
            {
                client.transportClosed("frame too large");
                return;
            }
            if (body.length == 0)
            {
                return;
            }
            client.receive(body);
        }
    }

    private void deliver(const NetworkEvent event)
    {
        if (event.session != session && event.kind != NetworkEventKind.sessionOpened)
        {
            return;
        }
        if (event.kind == NetworkEventKind.sessionOpened && event.session == session)
        {
            opened();
            return;
        }
        if (event.session != session)
        {
            return;
        }
        if (event.kind == NetworkEventKind.streamReadable && event.stream == control)
        {
            readControl();
        }
        else if (event.kind == NetworkEventKind.sessionClosed || event.kind == NetworkEventKind.transportError)
        {
            client.transportClosed("closed");
        }
    }

    private extern(C) static sulfur_event_flow onNetworkEvent(const(void)* payload, void* user)
    {
        (cast(AdminMemoryLink) user).deliver(*cast(const(NetworkEvent)*) payload);
        return SULFUR_EVENT_CONTINUE;
    }
}

private AdminReply request(AdminClient client, InMemoryNetwork network, AdministrationService service,
    string operation, PropertyValue parameters)
{
    int spins;
    return client.request(operation, parameters, {
        network.pump();
        service.executeQueued();
        network.pump();
        return ++spins < 6;
    });
}

private EngineContext serverWithGrants()
{
    auto server = EngineContext.create();
    assert(server !is null);
    DeploymentTokenGrant[] grants = [
        DeploymentTokenGrant("ada", tokenDigest("admin-token"), ["admin.*"]),
        DeploymentTokenGrant("bob", tokenDigest("status-token"), [adminStatusPermission]),
        DeploymentTokenGrant("carol", tokenDigest("play-token"), ["*"]),
    ];
    assert(server.participants().registerAuthenticator(new DeploymentTokenAuthenticator(grants)) ==
        ParticipantStatus.success);
    return server;
}

private AdminMemoryLink connectAdmin(EngineContext clientContext, NetworkCapability network, string principal,
    string token, NetworkPeer peer)
{
    auto client = new AdminClient();
    auto link = new AdminMemoryLink(clientContext, network, client, peer);
    link.storedCredential = ParticipantCredential("token", principal, cast(immutable(ubyte)[]) token.idup);
    link.storedName = principal;
    assert(link.openLink() == ProtocolStatus.success);
    return link;
}

unittest
{
    auto context = EngineContext.create();
    assert(context !is null);
    scope (exit) context.destroy();
    assert(!administrationEnabled(context));
    PropertyValue value;
    assert(context.configuration().get(settingAdminEnabled, value));
    assert(value.kind == PropertyValueKind.boolean && !value.booleanValue);
}

unittest
{
    auto server = serverWithGrants();
    scope (exit) server.destroy();
    auto clientContext = EngineContext.create();
    scope (exit) clientContext.destroy();
    auto network = new InMemoryNetwork();
    auto serverNetwork = network.side(server, 4433);
    auto clientNetwork = network.side(clientContext);
    NetworkEndpoint listening;
    assert(serverNetwork.listeningEndpoint(listening) == NetworkStatus.success);
    auto service = new AdministrationService(server);
    auto bridge = new AdminNetworkBridge(server, serverNetwork, service, listening, "/admin");
    assert(bridge.open() == SULFUR_STATUS_SUCCESS);
    scope (exit) bridge.close();
    bool shutdown;
    service.bindShutdown(() { shutdown = true; });
    bool admission = true;
    service.bindGameplayAdmission(() => admission, (bool open) { admission = open; });

    auto link = connectAdmin(clientContext, clientNetwork, "ada", "admin-token",
        NetworkPeer("127.0.0.1", 4433, "/admin"));
    scope (exit) link.closeLink();
    network.pump();
    assert(link.client.state() == AdminClientState.ready, link.client.closeDiagnostic());
    assert(server.participants().count(ParticipantState.joined) == 0);

    AdminReply status = request(link.client, network, service, "status", propMap(null));
    assert(status.status == AdminStatus.success, status.diagnostic);
    PropertyValue uptime;
    assert(propMapGet(status.result, "uptime", uptime));
    PropertyValue available;
    assert(propMapGet(uptime, "available", available) && !available.booleanValue);
    AdminReply session = request(link.client, network, service, "session.status", propMap(null));
    assert(session.status == AdminStatus.success, session.diagnostic);
    AdminReply saves = request(link.client, network, service, "save.list", propMap(null));
    assert(saves.status == AdminStatus.success, saves.diagnostic);

    auto limitedContext = EngineContext.create();
    scope (exit) limitedContext.destroy();
    auto limitedNetwork = network.side(limitedContext);
    auto limited = connectAdmin(limitedContext, limitedNetwork, "bob", "status-token",
        NetworkPeer("127.0.0.1", 4433, "/admin"));
    scope (exit) limited.closeLink();
    network.pump();
    assert(limited.client.state() == AdminClientState.ready, limited.client.closeDiagnostic());
    assert(server.participants().count(ParticipantState.joined) == 0);
    AdminReply denied = request(limited.client, network, service, "participant.list", propMap(null));
    assert(denied.status == AdminStatus.denied);
    bool sawDenial;
    foreach (record; service.audits())
    {
        if (record.operation == "participant.list" && record.outcome == "denied")
        {
            sawDenial = true;
        }
    }
    assert(sawDenial);

    static immutable operations = [
        "status", "module.list", "package.list", "participant.list", "participant.inspect",
        "participant.disconnect", "admission.status", "admission.open", "admission.close",
        "domain.list", "domain.inspect", "domain.start", "domain.pause", "domain.resume",
        "domain.stop", "domain.timeScale", "session.status", "session.new", "session.pause",
        "session.resume", "session.end", "session.continue", "save.list", "save.inspect",
        "save.create", "save.restore", "configuration.list", "configuration.inspect", "shutdown",
    ];
    foreach (operation; operations)
    {
        AdminReply reply = request(limited.client, network, service, operation, propMap([
            PropertyMapEntry("confirm", propBool(true)),
            PropertyMapEntry("id", operation.startsWith("domain") ? propString("missing") : propUint(1)),
            PropertyMapEntry("scope", propString("missing")),
            PropertyMapEntry("save", propString("missing")),
            PropertyMapEntry("key", propString("window.width")),
            PropertyMapEntry("value", propString("1")),
        ]));
        bool allowed = adminOperationPermission(operation) == adminStatusPermission;
        assert(allowed ? reply.status != AdminStatus.denied : reply.status == AdminStatus.denied, operation);
    }

    AdminReply confirmed = request(link.client, network, service, "shutdown", propMap(null));
    assert(confirmed.status == AdminStatus.confirmationRequired);
    AdminReply accepted = request(link.client, network, service, "shutdown",
        propMap([PropertyMapEntry("confirm", propBool(true))]));
    assert(accepted.status == AdminStatus.accepted, accepted.diagnostic);
    assert(shutdown);
    assert(server.participants().count(ParticipantState.joined) == 0);
}

unittest
{
    auto server = serverWithGrants();
    scope (exit) server.destroy();
    DomainConfig config;
    config.identifier = "world";
    config.name = "world";
    config.description = "administration test domain";
    config.stepMode = DomainStepMode.manual;
    config.timeScale = 1;
    config.fixedDeltaNanoseconds = 10;
    config.updateIntervalNanoseconds = 10;
    Domain world;
    assert(server.domains().create(config, world) == DomainStatus.success);
    GameManifest manifest;
    manifest.multiplayer.replicatedDomains = ["world"];
    auto authority = new AuthorityService(server, manifest);
    scope (exit) authority.close();
    import bluelava.core.participant : ParticipantId;
    ParticipantId administrator;
    assert(server.participants().addLocal("root", "Root", ["*"], administrator, true) ==
        ParticipantStatus.success);
    authority.admitParticipants();
    assert(!server.membership().isMember(administrator, "world"));
    ParticipantId player;
    assert(server.participants().addLocal("player", "Player", ["*"], player) == ParticipantStatus.success);
    authority.admitParticipants();
    assert(server.membership().isMember(player, "world"));

    auto clientContext = EngineContext.create();
    scope (exit) clientContext.destroy();
    auto network = new InMemoryNetwork();
    auto serverNetwork = network.side(server, 4433);
    auto clientNetwork = network.side(clientContext);
    NetworkEndpoint listening;
    assert(serverNetwork.listeningEndpoint(listening) == NetworkStatus.success);
    auto host = new ProtocolHost(server, ProtocolIdentity.init);
    scope (exit) host.close();
    auto gameplay = new NetworkParticipantBridge(server, serverNetwork, host, listening, "/game");
    assert(gameplay.open() == SULFUR_STATUS_SUCCESS);
    scope (exit) gameplay.close();
    auto admin = new AdministrationService(server);
    admin.bindGameplayAdmission(() => gameplay.acceptingGameplayConnections(),
        (bool accepting) { gameplay.setAcceptingGameplay(accepting); });
    auto adminBridge = new AdminNetworkBridge(server, serverNetwork, admin, listening, "/admin");
    assert(adminBridge.open() == SULFUR_STATUS_SUCCESS);
    scope (exit) adminBridge.close();
    auto taken = new AdminNetworkBridge(server, serverNetwork, admin, listening, "/admin");
    assert(taken.open() != SULFUR_STATUS_SUCCESS);

    auto adminLink = connectAdmin(clientContext, clientNetwork, "ada", "admin-token",
        NetworkPeer("127.0.0.1", 4433, "/admin"));
    scope (exit) adminLink.closeLink();
    auto playerClient = new ProtocolClient(ProtocolIdentity.init);
    playerClient.setCredential(ParticipantCredential("token", "carol",
        cast(immutable(ubyte)[]) "play-token".idup), "Carol");
    import bluelava.modules.network.authority_link : NetworkAuthorityLink;
    auto playerLink = new NetworkAuthorityLink(clientContext, clientNetwork, playerClient,
        NetworkPeer("127.0.0.1", 4433, "/game"));
    scope (exit) playerLink.closeLink();
    string diagnostic;
    assert(playerLink.openLink(diagnostic) == ProtocolStatus.success, diagnostic);
    network.pump();
    assert(playerClient.state() == ProtocolClientState.joined, playerClient.closeDiagnostic());
    assert(adminLink.client.state() == AdminClientState.ready, adminLink.client.closeDiagnostic());
    string joinedDump;
    foreach (info; server.participants().participants())
    {
        joinedDump ~= info.principal ~ ":" ~ info.state.to!string ~ " admin=" ~
            (info.administrative ? "1" : "0") ~ "; ";
    }
    assert(server.participants().count(ParticipantState.joined) == 3, joinedDump);

    AdminReply disconnected = request(adminLink.client, network, admin, "participant.disconnect",
        propMap([
            PropertyMapEntry("id", propUint(playerClient.participant().value)),
            PropertyMapEntry("confirm", propBool(true)),
            PropertyMapEntry("reason", propString("removed by an administrator")),
        ]));
    assert(disconnected.status == AdminStatus.success, disconnected.diagnostic);
    ParticipantInfo info;
    assert(server.participants().find(playerClient.participant(), info));
    assert(info.disconnectReason == ParticipantDisconnectReason.removed);
    assert(!server.participants().awaitingReconnection(playerClient.participant()));

    AdminReply closed = request(adminLink.client, network, admin, "admission.close",
        propMap([PropertyMapEntry("confirm", propBool(true))]));
    assert(closed.status == AdminStatus.success, closed.diagnostic);
    assert(!gameplay.acceptingGameplayConnections());
    auto lateContext = EngineContext.create();
    scope (exit) lateContext.destroy();
    auto lateNetwork = network.side(lateContext);
    auto lateClient = new ProtocolClient(ProtocolIdentity.init);
    lateClient.setCredential(ParticipantCredential("token", "carol",
        cast(immutable(ubyte)[]) "play-token".idup), "Carol");
    auto lateLink = new NetworkAuthorityLink(lateContext, lateNetwork, lateClient,
        NetworkPeer("127.0.0.1", 4433, "/game"));
    scope (exit) lateLink.closeLink();
    assert(lateLink.openLink(diagnostic) == ProtocolStatus.success, diagnostic);
    network.pump();
    assert(lateClient.state() != ProtocolClientState.joined);

    AdminReply started = request(adminLink.client, network, admin, "domain.start",
        propMap([PropertyMapEntry("id", propString("world"))]));
    assert(started.status == AdminStatus.success, started.diagnostic);
    assert(world.state() == DomainLifecycleState.running);
    AdminReply scaled = request(adminLink.client, network, admin, "domain.timeScale",
        propMap([
            PropertyMapEntry("id", propString("world")),
            PropertyMapEntry("value", propString("0.5")),
        ]));
    assert(scaled.status == AdminStatus.success, scaled.diagnostic);
    assert(world.timeScale() == 0.5);

    ConfigurationSettingPolicy policy;
    policy.identifier = "test.token";
    policy.displayName = "Token";
    policy.valueKind = PropertyValueKind.string;
    policy.hasDefault = true;
    policy.defaultValue = propString("hidden");
    policy.confidential = true;
    policy.overridableScopes = [ConfigurationScope.deployment];
    assert(server.configuration().registerEngineDefault(policy) == ManifestStatus.success);
    ConfigurationLayer layer;
    layer.scopeLevel = ConfigurationScope.deployment;
    layer.entries = [ConfigurationEntry("test.token", propString("super-secret-value"))];
    assert(server.configuration().applyLayer(layer) == ManifestStatus.success);
    AdminReply secret = request(adminLink.client, network, admin, "configuration.inspect",
        propMap([PropertyMapEntry("key", propString("test.token"))]));
    assert(secret.status == AdminStatus.success, secret.diagnostic);
    string rendered = formatProperty(secret.result, true);
    assert(!rendered.canFind("super-secret-value"));
    assert(!rendered.canFind("hidden"));

    AdminReply unset = request(adminLink.client, network, admin, "configuration.inspect",
        propMap([PropertyMapEntry("key", propString("scripting.webassembly.instructionLimit"))]));
    assert(unset.status == AdminStatus.success, unset.diagnostic);
    PropertyValue unsetValue;
    assert(!propMapGet(unset.result, "value", unsetValue));

    ubyte[4] huge = [0x00, 0x00, 0x20, 0x00];
    assert(adminLink.send(huge) == ProtocolStatus.success);
    network.pump();
    assert(adminLink.client.state() == AdminClientState.closed);
}
