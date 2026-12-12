// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.application.multiplayer;

import bluelava.application.options : ApplicationOptions, RemoteAuthorityOptions;
import bluelava.core.authentication;
import bluelava.core.command : CommandRoute, LocalCommandRoute;
import bluelava.core.context;
import bluelava.core.membership : MembershipStatus;
import bluelava.core.participant;
import bluelava.core.protocol;
import bluelava.core.replication;
import bluelava.modules.network.api : NetworkCapability, NetworkEndpoint, NetworkStatus, networkCapability;
import bluelava.modules.network.authority_link : NetworkAuthorityLink;
import bluelava.modules.network.participants : NetworkParticipantBridge;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.conv : to;
import std.file : exists, read;
import std.stdio : stderr;

/// Where the authoritative state of an application's game lives.
enum AuthorityMode : uint
{
    /// This process runs the game for its local participant only.
    local = 0,
    /// This process runs the game and also serves it to remote participants.
    listen = 1,
    /// A remote authority runs the game; this process replicates it.
    remote = 2,
}

/// The one selection point between local, listen-server and remote play. `--connect` selects
/// remote play when the manifest allows a remote authority. A configured listening endpoint selects
/// a listen server when the manifest allows one; otherwise the endpoint stays the scripts'
/// (AD-31). Everything else is local play.
bool selectAuthorityMode(const ApplicationOptions options, const GameManifest manifest, bool hasGame,
    out AuthorityMode mode, out string error)
{
    mode = AuthorityMode.local;
    if (options.remote.requested())
    {
        if (!hasGame)
        {
            error = "--connect requires a game, so that the Player can check it matches the authority's.";
            return false;
        }
        if (!manifest.multiplayer.allowRemoteAuthority)
        {
            error = "the game '" ~ manifest.identifier ~ "' does not allow play against a remote authority.";
            return false;
        }
        if (!options.localAuthority)
        {
            error = "--no-local-authority is implied by --connect; do not combine them.";
            return false;
        }
        mode = AuthorityMode.remote;
        return true;
    }
    if (hasGame && options.network.listener.bindAddress.length != 0 && manifest.multiplayer.allowListenServer)
    {
        mode = AuthorityMode.listen;
    }
    return true;
}

/// Adds the participant of a Player that runs the game itself. It is admitted to domains,
/// controls entities and submits commands exactly as a remote participant does, so gameplay code
/// does not depend on where the authority is. The local player is the machine's owner, so it holds
/// every permission.
bool addLocalPlayer(EngineContext context, string principal, string displayName, out ParticipantId participant,
    out string error)
{
    static immutable string[] everything = ["*"];
    ParticipantStatus status = context.participants().addLocal(principal, displayName, everything, participant);
    if (status != ParticipantStatus.success)
    {
        error = "unable to add the local player: " ~ status.to!string ~ ".";
        return false;
    }
    return true;
}

/// Authority side of multiplayer for one context, used alike by the dedicated Server, a listen
/// server and local play. It owns the protocol host and replication server, and admits every
/// joined participant (local or remote) to each replicated domain that exists: when the participant
/// joins, when a session transition creates domains, and on `admitParticipants`. Admission still
/// goes through `DomainMembership`, so its permission checks and limits apply. Transports attach to
/// `host()`. Call `close()` before destroying the context.
final class AuthorityService
{
    private EngineContext engine;
    private ProtocolHost protocolHost;
    private ReplicationServer replicationServer;
    private string[] domains;
    private sulfur_event_subscription participantSubscription;
    private sulfur_event_subscription sessionSubscription;
    private bool[string] reported;

    this(EngineContext context, const GameManifest manifest)
    {
        engine = context;
        domains = effectiveReplicatedDomains(manifest);
        protocolHost = new ProtocolHost(context, ProtocolIdentity.fromContext(context));
        replicationServer = new ReplicationServer(context, protocolHost);
        cast(void) engine.registerEvent(&participantLifecycleEventType, 0, &onParticipant, cast(void*) this,
            &participantSubscription);
        cast(void) engine.registerEvent(&sessionLifecycleEventType, 0, &onSession, cast(void*) this,
            &sessionSubscription);
    }

    ProtocolHost host()
    {
        return protocolHost;
    }

    ReplicationServer replication()
    {
        return replicationServer;
    }

    const(string)[] replicatedDomains() const
    {
        return domains;
    }

    /// Admits every joined participant to every existing replicated domain it is not a member of.
    void admitParticipants()
    {
        foreach (info; engine.participants().participants())
        {
            if (info.state == ParticipantState.joined)
            {
                admit(info.id);
            }
        }
    }

    void close()
    {
        foreach (subscription; [participantSubscription, sessionSubscription])
        {
            if (subscription != 0 && !engine.isDestroyed())
            {
                cast(void) engine.unregisterEvent(subscription);
            }
        }
        participantSubscription = 0;
        sessionSubscription = 0;
        replicationServer.close();
        protocolHost.close();
    }

    private void admit(ParticipantId participant)
    {
        ParticipantInfo info;
        if (engine.participants().find(participant, info) && info.administrative)
        {
            return;
        }
        foreach (domainIdentifier; domains)
        {
            Domain domain;
            if (!engine.domains().lookup(domainIdentifier, domain) ||
                engine.membership().isMember(participant, domainIdentifier))
            {
                continue;
            }
            MembershipStatus status = engine.membership().admit(participant, domainIdentifier);
            string key = participant.value.to!string ~ "/" ~ domainIdentifier;
            if (status != MembershipStatus.success && (key in reported) is null)
            {
                reported[key] = true;
                stderr.writeln("bluelava: participant ", participant.value, " was not admitted to '",
                    domainIdentifier, "': ", status.to!string, ".");
            }
        }
    }

    private extern(C) static sulfur_event_flow onParticipant(const(void)* payload, void* user)
    {
        try
        {
            auto event = cast(const(ParticipantLifecycleEvent)*) payload;
            if (event.currentState == ParticipantState.joined)
            {
                (cast(AuthorityService) user).admit(ParticipantId(event.participant));
            }
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow onSession(const(void)* payload, void* user)
    {
        try
        {
            (cast(AuthorityService) user).admitParticipants();
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

/// Registers `DeploymentTokenAuthenticator` with the token grants stored in a deployment or user
/// configuration database (`authentication_grant` drawer). Without grants, nothing is registered
/// and every remote login is refused.
bool registerAuthenticationGrants(EngineContext context, WardrobeResourceProvider configuration,
    out size_t count, out string error)
{
    DeploymentTokenGrant[] grants;
    if (!configuration.readAllAuthenticationGrants(grants, error))
    {
        error = "unable to read authentication grants: " ~ error;
        return false;
    }
    count = grants.length;
    if (grants.length == 0)
    {
        return true;
    }
    ParticipantStatus status = context.participants().registerAuthenticator(new DeploymentTokenAuthenticator(grants));
    if (status != ParticipantStatus.success)
    {
        error = "unable to register the token authenticator: " ~ status.to!string ~ ".";
        return false;
    }
    return true;
}

/// Serves `service` on `route` of the network capability's configured listening endpoint. The
/// authority owns that route only (AD-21): other routes stay free for game-defined services, and a
/// route another service already owns is refused.
bool serveOnNetwork(EngineContext context, AuthorityService service, string route,
    out NetworkParticipantBridge bridge, out string error)
{
    auto network = cast(NetworkCapability) context.modules().capabilityProvider(networkCapability);
    if (network is null)
    {
        error = "serving remote participants requires an active " ~ networkCapability ~ " provider.";
        return false;
    }
    NetworkEndpoint listener;
    if (network.listeningEndpoint(listener) != NetworkStatus.success)
    {
        error = "the network provider has no listening endpoint.";
        return false;
    }
    bridge = new NetworkParticipantBridge(context, network, service.host(), listener, route);
    sulfur_status status = bridge.open();
    if (status != SULFUR_STATUS_SUCCESS)
    {
        string why = bridge.diagnostic();
        bridge = null;
        error = "unable to serve remote participants on " ~ route ~ ": " ~
            (why.length != 0 ? why : sulfur_status_string(status).to!string) ~ ".";
        return false;
    }
    return true;
}

/// Progress of a connection to a remote authority.
enum RemoteSessionState : uint
{
    idle = 0,
    /// Opening the connection and completing the handshake.
    connecting,
    /// Joined; replication is running.
    joined,
    /// The connection was lost; reconnecting within the game's grace period (PD-24).
    reconnecting,
    /// The session is over. `RemoteAuthorityClient.failure()` says why.
    ended,
}

/// Why a remote session ended, in the style of `ManifestFailure`.
struct RemoteSessionFailure
{
    /// The state the session was in when it ended.
    RemoteSessionState stage;
    ParticipantDisconnectReason reason;
    string diagnostic;

    bool failed() const
    {
        return reason != ParticipantDisconnectReason.none && reason != ParticipantDisconnectReason.requested;
    }

    string describe() const
    {
        string text;
        final switch (stage)
        {
        case RemoteSessionState.idle:
        case RemoteSessionState.connecting:
            text = "could not join the remote authority";
            break;
        case RemoteSessionState.joined:
            text = "the remote session ended";
            break;
        case RemoteSessionState.reconnecting:
            text = "could not reconnect to the remote authority";
            break;
        case RemoteSessionState.ended:
            text = "the remote session had ended";
            break;
        }
        text ~= " (" ~ reason.to!string ~ ")";
        if (diagnostic.length != 0)
        {
            text ~= ": " ~ diagnostic;
        }
        return text;
    }
}

/// Emitted through Sulfur Events whenever a `RemoteAuthorityClient` changes state.
struct RemoteSessionEvent
{
    ulong contextIdentifier;
    RemoteSessionState previousState;
    RemoteSessionState currentState;
    ParticipantDisconnectReason reason;
}

static immutable sulfur_event_type remoteSessionEventType = sulfur_event_type(RemoteSessionEvent.sizeof,
    null, null, null, null);

/// How often a lost connection is retried while reconnecting.
enum ulong reconnectIntervalNanoseconds = 1_000_000_000;

/// Participant side of play against a remote authority for one context. It owns the protocol
/// client and replication client, opens the connection through a `ProtocolClientLink`, follows it
/// from a `SULFUR_RUNTIME_BEGIN_TICK` hook, and emits `remoteSessionEventType` on every change. A
/// connection lost after joining is retried every `reconnectIntervalNanoseconds` for the game's
/// reconnection grace period; the authority keeps the participant's record for that long (PD-24).
/// Gameplay submits commands through `commands()`, which predicts them. Call `close()` before
/// destroying the context.
final class RemoteAuthorityClient
{
    private EngineContext engine;
    private ProtocolClient protocolClient;
    private ReplicationClient replicationClient;
    private ProtocolClientLink link;
    private ulong graceNanoseconds;
    private RemoteSessionState currentState;
    private RemoteSessionFailure endFailure;
    private ulong waited;
    private ulong sinceAttempt;
    private sulfur_runtime_hook tickHook;

    this(EngineContext context, ProtocolIdentity identity, ulong reconnectionGraceNanoseconds)
    {
        engine = context;
        graceNanoseconds = reconnectionGraceNanoseconds;
        protocolClient = new ProtocolClient(identity);
        replicationClient = new ReplicationClient(context, protocolClient);
        cast(void) engine.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, 50, &onTick, cast(void*) this,
            &tickHook);
    }

    ProtocolClient protocol()
    {
        return protocolClient;
    }

    ReplicationClient replication()
    {
        return replicationClient;
    }

    /// Route for this participant's gameplay commands: sent to the authority and predicted.
    CommandRoute commands()
    {
        return replicationClient;
    }

    RemoteSessionState state() const
    {
        return currentState;
    }

    RemoteSessionFailure failure() const
    {
        return endFailure;
    }

    /// Starts connecting through `connectionLink` with `credential`.
    bool start(ProtocolClientLink connectionLink, const ParticipantCredential credential, string displayName,
        out string error)
    {
        if (currentState != RemoteSessionState.idle)
        {
            error = "the remote session has already started.";
            return false;
        }
        link = connectionLink;
        protocolClient.setCredential(credential, displayName);
        change(RemoteSessionState.connecting);
        if (link.openLink(error) != ProtocolStatus.success)
        {
            end(ParticipantDisconnectReason.transportFailed, error);
            return false;
        }
        return true;
    }

    /// Leaves the session with a goodbye. The authority ends the participant's record at once.
    void leave()
    {
        if (currentState == RemoteSessionState.ended || currentState == RemoteSessionState.idle)
        {
            return;
        }
        protocolClient.disconnect();
        end(ParticipantDisconnectReason.requested, null);
    }

    /// Follows the connection. The begin-tick hook calls this with each tick's delta; manual
    /// applications may call it themselves.
    void update(ulong deltaNanoseconds)
    {
        ProtocolClientState client = protocolClient.state();
        final switch (currentState)
        {
        case RemoteSessionState.idle:
        case RemoteSessionState.ended:
            return;
        case RemoteSessionState.connecting:
        case RemoteSessionState.reconnecting:
            if (client == ProtocolClientState.joined)
            {
                waited = 0;
                change(RemoteSessionState.joined);
                return;
            }
            if (client == ProtocolClientState.connecting || link.linkOpening())
            {
                return;
            }
            if (currentState == RemoteSessionState.connecting)
            {
                end(client == ProtocolClientState.closed ? protocolClient.closeReason()
                    : ParticipantDisconnectReason.transportFailed, closeDiagnostic());
                return;
            }
            retry(deltaNanoseconds);
            return;
        case RemoteSessionState.joined:
            if (client == ProtocolClientState.joined)
            {
                return;
            }
            ParticipantDisconnectReason reason = protocolClient.closeReason();
            if (graceNanoseconds != 0 && (reason == ParticipantDisconnectReason.transportFailed ||
                reason == ParticipantDisconnectReason.transportClosed))
            {
                replicationClient.connectionLost();
                waited = 0;
                sinceAttempt = reconnectIntervalNanoseconds;
                change(RemoteSessionState.reconnecting, reason);
                retry(0);
                return;
            }
            end(reason, closeDiagnostic());
            return;
        }
    }

    /// Stops following the connection, leaves if still connected, and removes the replicas.
    void close()
    {
        leave();
        if (tickHook != 0 && !engine.isDestroyed())
        {
            cast(void) engine.removeRuntimeHook(tickHook);
        }
        tickHook = 0;
        replicationClient.close();
        if (link !is null)
        {
            link.closeLink();
        }
    }

    private string closeDiagnostic()
    {
        string text = protocolClient.closeDiagnostic();
        return text.length != 0 || link is null ? text : link.linkDiagnostic();
    }

    private void retry(ulong deltaNanoseconds)
    {
        waited += deltaNanoseconds;
        sinceAttempt += deltaNanoseconds;
        if (waited >= graceNanoseconds)
        {
            end(ParticipantDisconnectReason.reconnectionExpired, "no connection within the grace period");
            return;
        }
        if (sinceAttempt < reconnectIntervalNanoseconds)
        {
            return;
        }
        sinceAttempt = 0;
        string diagnostic;
        cast(void) link.openLink(diagnostic);
    }

    private void end(ParticipantDisconnectReason reason, string diagnostic)
    {
        if (currentState == RemoteSessionState.ended)
        {
            return;
        }
        endFailure = RemoteSessionFailure(currentState, reason, diagnostic);
        change(RemoteSessionState.ended, reason);
    }

    private void change(RemoteSessionState next, ParticipantDisconnectReason reason = ParticipantDisconnectReason.none)
    {
        RemoteSessionEvent event;
        event.contextIdentifier = engine.id();
        event.previousState = currentState;
        event.currentState = next;
        event.reason = reason;
        currentState = next;
        if (!engine.isDestroyed())
        {
            cast(void) engine.emitEvent(&remoteSessionEventType, &event);
        }
    }

    private extern(C) static sulfur_status onTick(sulfur_runtime* runtime, const(sulfur_runtime_context)* frame,
        void* user)
    {
        try
        {
            (cast(RemoteAuthorityClient) user).update(frame is null ? 0 : frame.delta_ns);
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln("bluelava: remote session: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }
}

/// Connects `client` to the remote authority named by `options` over the active network capability.
bool connectOverNetwork(EngineContext context, RemoteAuthorityClient client, const ApplicationOptions options,
    out NetworkAuthorityLink link, out string error)
{
    auto network = cast(NetworkCapability) context.modules().capabilityProvider(networkCapability);
    if (network is null)
    {
        error = "--connect requires an active " ~ networkCapability ~ " provider; this build has none.";
        return false;
    }
    ParticipantCredential credential;
    if (!loadRemoteCredential(options.remote, credential, error))
    {
        return false;
    }
    link = new NetworkAuthorityLink(context, network, client.protocol(), options.remote.peer,
        options.network.clientCaFile);
    string displayName = options.remote.displayName.length != 0 ? options.remote.displayName
        : options.remote.principal;
    if (!client.start(link, credential, displayName, error))
    {
        error = "unable to connect to " ~ options.remote.peer.host ~ ":" ~ options.remote.peer.port.to!string ~
            ": " ~ error;
        return false;
    }
    return true;
}

/// Reads the participant's credential: the principal from the options and the secret from the
/// user's credential file, without its trailing line break.
bool loadRemoteCredential(const RemoteAuthorityOptions options, out ParticipantCredential credential,
    out string error)
{
    credential.scheme = options.credentialScheme;
    credential.principal = options.principal;
    if (options.credentialFile.length == 0)
    {
        return true;
    }
    if (!exists(options.credentialFile))
    {
        error = "the credential file '" ~ options.credentialFile ~ "' does not exist.";
        return false;
    }
    auto bytes = cast(const(ubyte)[]) read(options.credentialFile);
    while (bytes.length != 0 && (bytes[$ - 1] == '\n' || bytes[$ - 1] == '\r'))
    {
        bytes = bytes[0 .. $ - 1];
    }
    credential.secret = bytes.idup;
    return true;
}
