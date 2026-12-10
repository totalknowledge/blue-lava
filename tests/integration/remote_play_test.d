// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// End-to-end remote play: an authority context and a Player-style client context connected over
/// the in-memory network, through the same application layer the Player and Server use.
module remote_play_test;

import bluelava.application.multiplayer;
import bluelava.core.authentication;
import bluelava.core.command;
import bluelava.core.component_pool : ComponentLifecycleEvent, ComponentLifecycleEventKind,
    ComponentStatus, componentLifecycleEventType;
import bluelava.core.context;
import bluelava.core.domain : Domain, DomainConfig, DomainStepMode;
import bluelava.core.domain_types;
import bluelava.core.entity_control;
import bluelava.core.entity_model;
import bluelava.core.manifest;
import bluelava.core.membership;
import bluelava.core.modules : ModuleEngineCompatibility, ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.network_identity : NetworkEntityId;
import bluelava.core.participant;
import bluelava.core.persistence_model;
import bluelava.core.protocol;
import bluelava.core.types;
import bluelava.modules.network.api : NetworkEndpoint, NetworkPeer, NetworkStatus;
import bluelava.modules.network.authority_link : NetworkAuthorityLink;
import bluelava.modules.network.participants : NetworkParticipantBridge;
import bluelava.modules.network.testing : InMemoryNetwork;
import bluelava.sulfur.native;

@Component("remote.test.racer") @Replicated
struct Racer
{
    @Editable double position = 0;
    @Editable @NotReplicated int pitStrategy = 3;
}

@CommandPayload("remote.test.drive")
struct DrivePayload
{
    @Editable double distance = 0;
}

enum ulong second = 1_000_000_000;

GameManifest raceManifest()
{
    GameManifest manifest;
    manifest.identifier = "bluelava.test.race";
    manifest.title = "Remote race";
    manifest.gameVersion = ModuleVersion(1, 2, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
    DomainConfig track;
    track.identifier = "track";
    track.name = "Track";
    track.description = "replicated gameplay domain";
    track.stepMode = DomainStepMode.manual;
    DomainConfig hud;
    hud.identifier = "hud";
    hud.name = "HUD";
    hud.description = "client-local presentation domain";
    hud.stepMode = DomainStepMode.manual;
    manifest.startupDomains = [track, hud];
    manifest.multiplayer.allowRemoteAuthority = true;
    manifest.multiplayer.replicatedDomains = ["track"];
    manifest.multiplayer.reconnectionGraceNanoseconds = 60 * second;
    return manifest;
}

EngineContext raceContext(bool replica)
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    auto ctx = EngineContext.create(config);
    assert(ctx !is null);
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    assert(ctx.types().register!Racer("remote.test") == TypeRegistrationStatus.success);
    assert(ctx.types().register!DrivePayload("remote.test") == TypeRegistrationStatus.success);
    ManifestFailure failure;
    assert(ctx.applyManifest(raceManifest(), failure) == ManifestStatus.success, failure.describe());
    foreach (identifier; ["track", "hud"])
    {
        Domain domain;
        assert(ctx.domains().lookup(identifier, domain));
        if (replica && identifier == "track")
        {
            assert(domain.setAuthority(DomainAuthority.replica) == DomainStatus.success);
        }
        assert(domain.start() == DomainStatus.success);
    }
    // The same gameplay rule runs on the authority and, as prediction, on the client.
    assert(ctx.commands().register(CommandDescriptor("remote.test.drive", "remote.test.drive", "race.drive",
        CommandTarget.controlledEntity), (ref CommandExecution execution) {
            Racer* racer = execution.domain.components().get!Racer(execution.target);
            racer.position += (cast(const(DrivePayload)*) execution.payload).distance;
            return CommandResult(CommandStatus.applied);
        }) == CommandStatus.success);
    return ctx;
}

DeploymentTokenGrant grant(string principal, string token)
{
    DeploymentTokenGrant result;
    result.principal = principal;
    sulfur_sha256_digest digest;
    assert(sulfur_sha256_single(token.ptr, token.length, &digest) == SULFUR_STATUS_SUCCESS);
    result.tokenDigest = digest.bytes;
    result.permissions = ["bluelava.domain.join.*", "race.drive"];
    return result;
}

/// What a presentation provider (scene, audio, UI) would see on the client.
struct ObservedLifecycle
{
    EntityLifecycleEventKind[] entities;
    string[] components;
}

extern(C) sulfur_event_flow observeEntity(const(void)* payload, void* user)
{
    (cast(ObservedLifecycle*) user).entities ~= (cast(const(EntityLifecycleEvent)*) payload).kind;
    return SULFUR_EVENT_CONTINUE;
}

extern(C) sulfur_event_flow observeComponent(const(void)* payload, void* user)
{
    auto event = cast(const(ComponentLifecycleEvent)*) payload;
    if (event.kind == ComponentLifecycleEventKind.added)
    {
        (cast(ObservedLifecycle*) user).components ~= event.typeIdentifier();
    }
    return SULFUR_EVENT_CONTINUE;
}

ParticipantCredential token(string principal, string secret)
{
    return ParticipantCredential("token", principal, cast(immutable(ubyte)[]) secret);
}

// Connect, authenticate, join, snapshot, command with prediction, replication, a lost connection
// with reconnection inside the grace period, and leaving: everything the Player's remote mode does,
// with the authority's application layer as the Server runs it.
unittest
{
    auto authorityContext = raceContext(false);
    scope (exit) authorityContext.destroy();
    auto clientContext = raceContext(true);
    scope (exit) clientContext.destroy();
    auto strangerContext = raceContext(true);
    scope (exit) strangerContext.destroy();

    assert(authorityContext.participants().registerAuthenticator(
        new DeploymentTokenAuthenticator([grant("alice", "alice-token")])) == ParticipantStatus.success);
    auto authority = new AuthorityService(authorityContext, raceManifest());
    scope (exit) authority.close();
    assert(authority.replicatedDomains() == ["track"]);

    auto network = new InMemoryNetwork();
    auto serverNetwork = network.side(authorityContext, 4433);
    NetworkEndpoint listening;
    assert(serverNetwork.listeningEndpoint(listening) == NetworkStatus.success);
    auto bridge = new NetworkParticipantBridge(authorityContext, serverNetwork, authority.host(), listening,
        "/game");
    assert(bridge.open() == SULFUR_STATUS_SUCCESS);
    scope (exit) bridge.close();

    Domain track;
    assert(authorityContext.domains().lookup("track", track));
    Entity car;
    assert(track.entities().create(EntityConfig(1, "car"), car) == EntityStatus.success);
    assert(track.components().attach!Racer(car.reference(), Racer(10, 7)) == ComponentStatus.success);
    ulong time;
    void step()
    {
        network.pump();
        authorityContext.commands().applyQueued();
        time += 50_000_000;
        authority.replication().replicate(time);
        network.pump();
    }

    // A wrong token is refused with a structured reason.
    auto stranger = new RemoteAuthorityClient(strangerContext, ProtocolIdentity.fromContext(strangerContext),
        60 * second);
    scope (exit) stranger.close();
    auto strangerLink = new NetworkAuthorityLink(strangerContext, network.side(strangerContext), stranger.protocol(),
        NetworkPeer("localhost", 4433));
    string error;
    assert(stranger.start(strangerLink, token("alice", "guess"), "Mallory", error), error);
    network.pump();
    stranger.update(0);
    assert(stranger.state() == RemoteSessionState.ended);
    assert(stranger.failure().failed() && stranger.failure().stage == RemoteSessionState.connecting);
    assert(stranger.failure().reason == ParticipantDisconnectReason.authenticationFailed);

    // Replicas go through the ordinary entity and component pools and lifecycle events, so
    // providers bind to them exactly as to local entities.
    ObservedLifecycle observed;
    sulfur_event_subscription entitySubscription;
    sulfur_event_subscription componentSubscription;
    assert(clientContext.registerEvent(&entityLifecycleEventType, 0, &observeEntity, &observed,
        &entitySubscription) == SULFUR_STATUS_SUCCESS);
    assert(clientContext.registerEvent(&componentLifecycleEventType, 0, &observeComponent, &observed,
        &componentSubscription) == SULFUR_STATUS_SUCCESS);
    scope (exit)
    {
        cast(void) clientContext.unregisterEvent(entitySubscription);
        cast(void) clientContext.unregisterEvent(componentSubscription);
    }

    // Connect, authenticate and join; the authority admits the participant to the replicated domain.
    auto client = new RemoteAuthorityClient(clientContext, ProtocolIdentity.fromContext(clientContext),
        60 * second);
    scope (exit) client.close();
    auto link = new NetworkAuthorityLink(clientContext, network.side(clientContext), client.protocol(),
        NetworkPeer("localhost", 4433));
    assert(client.start(link, token("alice", "alice-token"), "Alice", error), error);
    assert(client.state() == RemoteSessionState.connecting);
    network.pump();
    client.update(0);
    assert(client.state() == RemoteSessionState.joined);
    ParticipantId alice = client.protocol().participant();
    ParticipantInfo info;
    assert(authorityContext.participants().find(alice, info) && info.principal == "alice");
    assert(authorityContext.membership().isMember(alice, "track"));
    assert(!authorityContext.membership().isMember(alice, "hud"));
    assert(authorityContext.entityControl().assignOwner(car.reference(), alice) == EntityControlStatus.success);

    // The snapshot fills the replica domain; unreplicated state stays on the authority.
    step();
    NetworkEntityId carId;
    assert(authorityContext.networkEntities().find(car.reference(), carId));
    EntityReference replicaCar;
    assert(client.replication().entity("track", carId, replicaCar));
    Domain replicaTrack;
    assert(clientContext.domains().lookup("track", replicaTrack));
    assert(replicaTrack.authority() == DomainAuthority.replica);
    Racer* seen = replicaTrack.components().get!Racer(replicaCar);
    assert(seen !is null && seen.position == 10 && seen.pitStrategy == 3);
    assert(observed.entities.length != 0 && observed.entities[0] == EntityLifecycleEventKind.created);
    assert(observed.components == ["remote.test.racer"]);
    Domain clientHud;
    assert(clientContext.domains().lookup("hud", clientHud) && clientHud.authority() == DomainAuthority.authoritative);

    // Commands go through the same route interface the input bindings use: predicted at once,
    // applied by the authority, and confirmed by replication.
    CommandRoute route = client.commands();
    assert(route.controlledEntities("track") == [replicaCar]);
    string diagnostic;
    assert(route.submitCommand("track", "remote.test.drive", replicaCar,
        propMap([PropertyMapEntry("distance", propFloat(5))]), diagnostic) == CommandStatus.queued, diagnostic);
    assert(seen.position == 15);
    step();
    step();
    assert(track.components().get!Racer(car.reference()).position == 15);
    assert(seen.position == 15 && client.replication().pendingPredictions() == 0);

    // The connection is lost: the client reconnects within the grace period as the same
    // participant, and the authoritative state is resynchronized.
    network.severAll();
    network.pump();
    client.update(0);
    assert(client.state() == RemoteSessionState.reconnecting);
    assert(authorityContext.participants().awaitingReconnection(alice));
    track.components().get!Racer(car.reference()).position = 40;
    client.update(second);
    network.pump();
    client.update(0);
    assert(client.state() == RemoteSessionState.joined);
    assert(client.protocol().participant() == alice);
    assert(authorityContext.entityControl().owner(car.reference()) == alice);
    // The authority continues its update sequence; the replica asks for a snapshot on the first one.
    step();
    step();
    assert(client.replication().synchronized_("track"));
    assert(client.replication().entity("track", carId, replicaCar));
    Racer* resynchronized = replicaTrack.components().get!Racer(replicaCar);
    assert(resynchronized !is null && resynchronized.position == 40);

    // Leaving sends a goodbye; the authority ends the participant at once.
    client.leave();
    network.pump();
    assert(client.state() == RemoteSessionState.ended);
    assert(!client.failure().failed() && client.failure().reason == ParticipantDisconnectReason.requested);
    assert(authorityContext.participants().find(alice, info) && info.state == ParticipantState.disconnected);
    assert(!authorityContext.participants().awaitingReconnection(alice));
}

// Authority selection: one decision from the manifest and the options, shared by the Player.
unittest
{
    import bluelava.application.options : ApplicationOptions;

    GameManifest manifest = raceManifest();
    ApplicationOptions options;
    AuthorityMode mode;
    string error;
    assert(selectAuthorityMode(options, manifest, true, mode, error) && mode == AuthorityMode.local);
    options.network.listener.bindAddress = "127.0.0.1";
    assert(selectAuthorityMode(options, manifest, true, mode, error) && mode == AuthorityMode.local);
    manifest.multiplayer.allowListenServer = true;
    assert(selectAuthorityMode(options, manifest, true, mode, error) && mode == AuthorityMode.listen);
    options.network.listener.bindAddress = null;
    options.remote.peer = NetworkPeer("example.invalid", 4433);
    assert(selectAuthorityMode(options, manifest, true, mode, error) && mode == AuthorityMode.remote);
    assert(!selectAuthorityMode(options, manifest, false, mode, error));
    manifest.multiplayer.allowRemoteAuthority = false;
    manifest.multiplayer.allowListenServer = false;
    assert(!selectAuthorityMode(options, manifest, true, mode, error));
}
