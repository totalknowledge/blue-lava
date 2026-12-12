// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.participant;

import bluelava.core.authentication;
import bluelava.core.context : EngineContext;
import bluelava.core.persistence_model : persistencePatternMatches;
import bluelava.core.types : validIdentifier;
import bluelava.sulfur.native;

/// Stable identity of a participant within one engine context. Identifiers are allocated in
/// increasing order starting at 1 and are never reused by the same context, so an identifier
/// kept after its participant was forgotten cannot name a different participant.
struct ParticipantId
{
    ulong value;

    bool valid() const
    {
        return value != 0;
    }
}

/// Whether the participant acts through this process or through a transport connection.
enum ParticipantKind : uint
{
    local = 0,
    remote = 1,
}

/// Lifecycle of a participant. Remote participants move from `connecting` through
/// `authenticating` to `joined`, and only an accepted `ParticipantRegistry.authenticate` call
/// joins them. Local participants are `joined` when added. Every participant ends in
/// `disconnected`, optionally passing through `disconnecting`.
enum ParticipantState : uint
{
    connecting = 0,
    authenticating = 1,
    joined = 2,
    disconnecting = 3,
    disconnected = 4,
}

/// Why a participant left or is leaving.
enum ParticipantDisconnectReason : uint
{
    none = 0,
    /// The participant asked to leave.
    requested = 1,
    /// The authority removed the participant.
    removed = 2,
    /// The transport connection closed.
    transportClosed = 3,
    /// The transport connection failed.
    transportFailed = 4,
    /// Authentication or authorization was refused.
    authenticationFailed = 5,
    /// The participant stopped responding within the configured time.
    timedOut = 6,
    /// The engine context was destroyed.
    shutdown = 7,
    /// The participant sent a message the shared protocol does not allow.
    protocolViolation = 8,
    /// The participant runs a different protocol, game or content package version.
    incompatibleVersion = 9,
    /// Another login of the same principal was refused or replaced this one (`DuplicateLoginPolicy`).
    duplicateLogin = 10,
    /// The reconnection grace period ended before the participant reconnected.
    reconnectionExpired = 11,
    /// This temporary record was merged into the participant's previous record on reconnection.
    reconnected = 12,
}

/// What happens when a remote participant authenticates as a principal that a `joined` remote
/// participant already acts as. Local participants are not affected.
enum DuplicateLoginPolicy : uint
{
    /// The earlier connection is disconnected with reason `duplicateLogin` and the new connection
    /// takes over its record, keeping its identifier, memberships and entity control.
    replaceExisting = 0,
    /// The new connection is disconnected with reason `duplicateLogin`.
    rejectNew = 1,
    /// Both connections join as separate participants.
    allow = 2,
}

/// How long a remote participant whose connection was lost may reconnect and reclaim its record,
/// and how duplicate logins are handled. A grace period of zero disables reconnection.
struct ParticipantReconnectionPolicy
{
    ulong gracePeriodNanoseconds;
    DuplicateLoginPolicy duplicateLogin = DuplicateLoginPolicy.replaceExisting;
}

/// Status codes returned by ParticipantRegistry operations.
enum ParticipantStatus : uint
{
    success = 0,
    invalidArgument,
    invalidState,
    notFound,
    duplicateConnection,
    contextDestroyed,
    /// The authenticator refused the credential, or no authenticator handles its scheme. The
    /// participant is now `disconnected` with reason `authenticationFailed`.
    authenticationRejected,
    /// The authenticator could not decide. The participant is still `authenticating`.
    authenticationUnavailable,
    /// An authenticator with the same identifier or credential scheme is already registered.
    duplicateAuthenticator,
    /// The principal is already joined and `DuplicateLoginPolicy.rejectNew` applies. The
    /// participant is now `disconnected` with reason `duplicateLogin`.
    duplicateLogin,
}

/// Transport-neutral reference to the connection a remote participant uses. `transport` is the
/// capability or provider identifier that issued the handle, such as `bluelava.network`, and
/// `handle` is that transport's session handle. Core never interprets the handle.
struct ParticipantConnection
{
    string transport;
    ulong handle;
}

/// Snapshot of a participant's registry record.
struct ParticipantInfo
{
    ParticipantId id;
    ParticipantKind kind;
    ParticipantState state;
    /// Empty for local participants.
    ParticipantConnection connection;
    string displayName;
    ParticipantDisconnectReason disconnectReason;
    /// Stable identity the participant acts as. Set when a local participant is added and when a
    /// remote participant is authenticated; empty before that.
    string principal;
    /// Permission identifiers granted by authentication, or given to a local participant.
    string[] permissions;
    /// An administrative connection. It is not admitted to replicated domains and cannot
    /// reclaim its record after a disconnect.
    bool administrative;
}

/// Sulfur event payload emitted for every participant state change, including addition.
/// `previousState` equals `currentState` when a participant is added.
struct ParticipantLifecycleEvent
{
    ulong contextIdentifier;
    ulong participant;
    ParticipantKind kind;
    ParticipantState previousState;
    ParticipantState currentState;
    ParticipantDisconnectReason reason;
    ulong connectionHandle;
    char[64] transport = '\0';
    /// True when a `disconnected` participant may still reconnect and reclaim its record, so its
    /// memberships and entity control are kept until the reconnection grace period ends.
    bool awaitingReconnection;
}

/// Sulfur event type for participant lifecycle notifications.
static immutable sulfur_event_type participantLifecycleEventType = sulfur_event_type(
    ParticipantLifecycleEvent.sizeof, null, null, null, null);

/// Context-owned registry of the participants taking part in this context's simulation.
///
/// The registry records identity, connection and lifecycle only. Transport providers or the
/// application report connection changes to it; authentication, domain membership, ownership and
/// command authority build on the identities it allocates. Owner-thread only, like the context.
final class ParticipantRegistry
{
    private EngineContext engine;
    private ParticipantInfo[ulong] records;
    private ulong[] order;
    private ulong[ParticipantConnection] connections;
    private ParticipantAuthenticator[string] authenticatorsByIdentifier;
    private ParticipantAuthenticator[string] authenticatorsByScheme;
    private ulong nextIdentifier = 1;
    private ParticipantReconnectionPolicy reconnection;
    private ulong reconnectionClock;
    private ulong[string] awaitingByPrincipal;
    private ulong[ulong] reconnectionDeadlines;
    private sulfur_runtime_hook reconnectionHook;
    private bool destroyed;

    package this(EngineContext owningContext)
    {
        engine = owningContext;
    }

    /// Registers the begin-tick hook that ends expired reconnection grace periods. Called once by
    /// `EngineContext.create`.
    package sulfur_status attach()
    {
        return engine.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, 0, &advanceReconnectionClock,
            cast(void*) this, &reconnectionHook);
    }

    /// Replaces the reconnection and duplicate-login policy. Participants already waiting keep the
    /// deadline they were given.
    void setReconnectionPolicy(ParticipantReconnectionPolicy policy)
    {
        reconnection = policy;
    }

    ParticipantReconnectionPolicy reconnectionPolicy() const
    {
        return reconnection;
    }

    /// Whether a `disconnected` participant may still reconnect and reclaim its record.
    bool awaitingReconnection(ParticipantId participant) const
    {
        return (participant.value in reconnectionDeadlines) !is null;
    }

    /// Advances the reconnection clock and ends the grace period of every participant whose
    /// deadline has passed, in the order they were added. Their final `disconnected` event has
    /// reason `reconnectionExpired` and `awaitingReconnection` false, so memberships and entity
    /// control end then. The begin-tick hook calls this with each tick's delta; applications in
    /// manual execution may call it directly.
    void advanceReconnectionTime(ulong elapsedNanoseconds)
    {
        if (!ready())
        {
            return;
        }
        reconnectionClock += elapsedNanoseconds;
        if (reconnectionDeadlines.length == 0)
        {
            return;
        }
        foreach (identifier; order.dup)
        {
            const(ulong)* deadline = identifier in reconnectionDeadlines;
            if (deadline !is null && *deadline <= reconnectionClock)
            {
                endReconnectionWait(identifier);
            }
        }
    }

    /// Registers an authentication provider. Its identifier and each of its credential schemes
    /// must not already be registered.
    ParticipantStatus registerAuthenticator(ParticipantAuthenticator authenticator)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        if (authenticator is null || !validIdentifier(authenticator.authenticatorIdentifier()) ||
            authenticator.credentialSchemes().length == 0)
        {
            return ParticipantStatus.invalidArgument;
        }
        if ((authenticator.authenticatorIdentifier() in authenticatorsByIdentifier) !is null)
        {
            return ParticipantStatus.duplicateAuthenticator;
        }
        foreach (scheme; authenticator.credentialSchemes())
        {
            if (!validIdentifier(scheme))
            {
                return ParticipantStatus.invalidArgument;
            }
            if ((scheme in authenticatorsByScheme) !is null)
            {
                return ParticipantStatus.duplicateAuthenticator;
            }
        }
        authenticatorsByIdentifier[authenticator.authenticatorIdentifier().idup] = authenticator;
        foreach (scheme; authenticator.credentialSchemes())
        {
            authenticatorsByScheme[scheme.idup] = authenticator;
        }
        return ParticipantStatus.success;
    }

    /// Removes an authentication provider. Participants it already authenticated keep their
    /// principal and permissions.
    ParticipantStatus unregisterAuthenticator(string authenticatorIdentifier)
    {
        ParticipantAuthenticator* found = authenticatorIdentifier in authenticatorsByIdentifier;
        if (found is null)
        {
            return ParticipantStatus.notFound;
        }
        foreach (scheme; (*found).credentialSchemes())
        {
            authenticatorsByScheme.remove(scheme);
        }
        authenticatorsByIdentifier.remove(authenticatorIdentifier);
        return ParticipantStatus.success;
    }

    /// Adds a participant that acts through this process, such as the player of a local game.
    /// It is `joined` immediately with `principal` and `permissions`. `displayName` may be empty.
    ParticipantStatus addLocal(string principal, string displayName, const(string)[] permissions,
        out ParticipantId participant, bool administrative = false)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        if (!validIdentifier(principal))
        {
            return ParticipantStatus.invalidArgument;
        }

        ParticipantInfo info;
        info.id = ParticipantId(nextIdentifier++);
        info.kind = ParticipantKind.local;
        info.state = ParticipantState.joined;
        info.displayName = displayName;
        info.principal = principal.idup;
        info.permissions = copyPermissions(permissions);
        info.administrative = administrative;
        insert(info);
        participant = info.id;
        notify(info, info.state);
        return ParticipantStatus.success;
    }

    /// Adds a participant for a newly accepted or opened transport connection. It starts in
    /// `connecting`. A connection already held by a participant that is not `disconnected` is
    /// rejected with `duplicateConnection`.
    ParticipantStatus addRemote(ParticipantConnection connection, out ParticipantId participant,
        bool administrative = false)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        if (!validIdentifier(connection.transport) || connection.handle == 0)
        {
            return ParticipantStatus.invalidArgument;
        }
        if ((connection in connections) !is null)
        {
            return ParticipantStatus.duplicateConnection;
        }

        ParticipantInfo info;
        info.id = ParticipantId(nextIdentifier++);
        info.kind = ParticipantKind.remote;
        info.state = ParticipantState.connecting;
        info.connection = ParticipantConnection(connection.transport.idup, connection.handle);
        info.administrative = administrative;
        insert(info);
        connections[info.connection] = info.id.value;
        participant = info.id;
        notify(info, info.state);
        return ParticipantStatus.success;
    }

    /// Moves a remote participant from `connecting` to `authenticating`.
    ParticipantStatus beginAuthentication(ParticipantId participant)
    {
        return transition(participant, ParticipantState.connecting, ParticipantState.authenticating,
            true);
    }

    /// Decides an `authenticating` remote participant's credential with the authenticator
    /// registered for its scheme. This is the only way a remote participant joins. On acceptance
    /// the participant records the principal and permissions and becomes `joined`. On rejection,
    /// or when no authenticator handles the scheme, it is disconnected with reason
    /// `authenticationFailed`. When the authenticator is unavailable it stays `authenticating`.
    ///
    /// When the principal has a record waiting for reconnection, or `replaceExisting` displaces a
    /// joined record, the connection takes over that record: the temporary record is retired with
    /// reason `reconnected` and removed, the earlier record becomes `joined` again with the new
    /// connection, and `participant` is set to the earlier identifier.
    ParticipantStatus authenticate(ref ParticipantId participant, const ParticipantCredential credential,
        out AuthenticationResult result)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        ParticipantInfo* info = participant.value in records;
        if (info is null)
        {
            return ParticipantStatus.notFound;
        }
        if (info.kind != ParticipantKind.remote || info.state != ParticipantState.authenticating)
        {
            return ParticipantStatus.invalidState;
        }

        ParticipantAuthenticator* authenticator = credential.scheme in authenticatorsByScheme;
        if (authenticator is null)
        {
            result.outcome = AuthenticationOutcome.rejected;
            result.diagnostic = "no authenticator handles credential scheme '" ~ credential.scheme ~ "'";
        }
        else
        {
            result = (*authenticator).authenticate(*info, credential);
        }

        if (result.outcome == AuthenticationOutcome.unavailable)
        {
            return ParticipantStatus.authenticationUnavailable;
        }
        if (result.outcome == AuthenticationOutcome.accepted && !validIdentifier(result.principal))
        {
            result.outcome = AuthenticationOutcome.rejected;
            result.diagnostic = "authenticator accepted an invalid principal";
        }
        if (result.outcome != AuthenticationOutcome.accepted)
        {
            info.disconnectReason = ParticipantDisconnectReason.authenticationFailed;
            disconnect(*info);
            return ParticipantStatus.authenticationRejected;
        }

        ParticipantId existing;
        if (reconnection.duplicateLogin != DuplicateLoginPolicy.allow &&
            findRemoteByPrincipal(result.principal, existing))
        {
            if (reconnection.duplicateLogin == DuplicateLoginPolicy.rejectNew)
            {
                result.diagnostic = "principal '" ~ result.principal ~ "' is already joined";
                info.disconnectReason = ParticipantDisconnectReason.duplicateLogin;
                disconnect(*info);
                return ParticipantStatus.duplicateLogin;
            }
            ParticipantInfo* replaced = existing.value in records;
            replaced.disconnectReason = ParticipantDisconnectReason.duplicateLogin;
            disconnect(*replaced);
        }
        if (const(ulong)* previous = result.principal in awaitingByPrincipal)
        {
            reclaim(participant, *previous, result.permissions);
            return ParticipantStatus.success;
        }

        info = participant.value in records;
        info.principal = result.principal.idup;
        info.permissions = copyPermissions(result.permissions);
        info.state = ParticipantState.joined;
        notify(*info, ParticipantState.authenticating);
        return ParticipantStatus.success;
    }

    /// Decides a credential without creating a participant. Administrative connections use this so
    /// they are not joined, admitted to domains, or given entity ownership. The secret is not stored.
    ParticipantStatus checkCredential(const ParticipantCredential credential, out AuthenticationResult result)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        if (!validIdentifier(credential.scheme) || !validIdentifier(credential.principal))
        {
            return ParticipantStatus.invalidArgument;
        }
        ParticipantAuthenticator* authenticator = credential.scheme in authenticatorsByScheme;
        if (authenticator is null)
        {
            result.outcome = AuthenticationOutcome.rejected;
            result.diagnostic = "no authenticator handles credential scheme '" ~ credential.scheme ~ "'";
            return ParticipantStatus.authenticationRejected;
        }
        ParticipantInfo temporary;
        temporary.kind = ParticipantKind.remote;
        temporary.state = ParticipantState.authenticating;
        result = (*authenticator).authenticate(temporary, credential);
        if (result.outcome == AuthenticationOutcome.unavailable)
        {
            return ParticipantStatus.authenticationUnavailable;
        }
        if (result.outcome != AuthenticationOutcome.accepted || !validIdentifier(result.principal))
        {
            if (result.diagnostic.length == 0)
            {
                result.diagnostic = "authentication was rejected";
            }
            return ParticipantStatus.authenticationRejected;
        }
        return ParticipantStatus.success;
    }

    /// Whether a `joined` participant holds `permission`, directly or through a granted permission
    /// ending in `*`. Participants in any other state hold no permissions.
    bool permits(ParticipantId participant, string permission) const
    {
        const(ParticipantInfo)* info = participant.value in records;
        if (info is null || info.state != ParticipantState.joined || permission.length == 0)
        {
            return false;
        }
        foreach (granted; info.permissions)
        {
            if (persistencePatternMatches(granted, permission))
            {
                return true;
            }
        }
        return false;
    }

    /// Records that a participant is leaving. Valid from `connecting`, `authenticating` or
    /// `joined`. The connection stays associated until `completeDisconnect`.
    ParticipantStatus beginDisconnect(ParticipantId participant, ParticipantDisconnectReason reason)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        if (reason == ParticipantDisconnectReason.none)
        {
            return ParticipantStatus.invalidArgument;
        }
        ParticipantInfo* info = participant.value in records;
        if (info is null)
        {
            return ParticipantStatus.notFound;
        }
        if (info.state == ParticipantState.disconnecting ||
            info.state == ParticipantState.disconnected)
        {
            return ParticipantStatus.invalidState;
        }

        ParticipantState previous = info.state;
        info.state = ParticipantState.disconnecting;
        info.disconnectReason = reason;
        notify(*info, previous);
        return ParticipantStatus.success;
    }

    /// Marks a participant `disconnected` and releases its connection, so the transport may
    /// reuse the handle. Valid from any other state, because a transport can close without
    /// warning. `reason` is required unless `beginDisconnect` already recorded one; a recorded
    /// reason is kept. The record remains readable until `forget`.
    ParticipantStatus completeDisconnect(ParticipantId participant,
        ParticipantDisconnectReason reason = ParticipantDisconnectReason.none)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        ParticipantInfo* info = participant.value in records;
        if (info is null)
        {
            return ParticipantStatus.notFound;
        }
        if (info.state == ParticipantState.disconnected)
        {
            return ParticipantStatus.invalidState;
        }
        if (info.disconnectReason == ParticipantDisconnectReason.none)
        {
            if (reason == ParticipantDisconnectReason.none)
            {
                return ParticipantStatus.invalidArgument;
            }
            info.disconnectReason = reason;
        }
        disconnect(*info);
        return ParticipantStatus.success;
    }

    /// Removes a `disconnected` participant's record. Its identifier is not reused.
    ParticipantStatus forget(ParticipantId participant)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        ParticipantInfo* info = participant.value in records;
        if (info is null)
        {
            return ParticipantStatus.notFound;
        }
        if (info.state != ParticipantState.disconnected)
        {
            return ParticipantStatus.invalidState;
        }
        if (awaitingReconnection(participant))
        {
            endReconnectionWait(participant.value);
        }

        records.remove(participant.value);
        removeFromOrder(participant.value);
        return ParticipantStatus.success;
    }

    /// Sets the participant's display name. Not valid once `disconnected`.
    ParticipantStatus setDisplayName(ParticipantId participant, string displayName)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        ParticipantInfo* info = participant.value in records;
        if (info is null)
        {
            return ParticipantStatus.notFound;
        }
        if (info.state == ParticipantState.disconnected)
        {
            return ParticipantStatus.invalidState;
        }
        info.displayName = displayName;
        return ParticipantStatus.success;
    }

    /// Marks a participant administrative before it is admitted to gameplay. Already disconnected
    /// records cannot change.
    ParticipantStatus setAdministrative(ParticipantId participant)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        ParticipantInfo* info = participant.value in records;
        if (info is null)
        {
            return ParticipantStatus.notFound;
        }
        if (info.state == ParticipantState.disconnected)
        {
            return ParticipantStatus.invalidState;
        }
        info.administrative = true;
        return ParticipantStatus.success;
    }

    /// Reads a participant's record.
    bool find(ParticipantId participant, out ParticipantInfo info) const
    {
        if (const(ParticipantInfo)* found = participant.value in records)
        {
            info = copyInfo(*found);
            return true;
        }
        return false;
    }

    /// Finds the participant that currently holds a connection.
    bool findByConnection(ParticipantConnection connection, out ParticipantId participant) const
    {
        if (const(ulong)* found = connection in connections)
        {
            participant = ParticipantId(*found);
            return true;
        }
        return false;
    }

    /// Finds the most recently added `joined` participant acting as `principal`.
    bool findByPrincipal(string principal, out ParticipantId participant) const
    {
        foreach_reverse (identifier; order)
        {
            const(ParticipantInfo)* info = identifier in records;
            if (info !is null && info.state == ParticipantState.joined && info.principal == principal)
            {
                participant = info.id;
                return true;
            }
        }
        return false;
    }

    /// Records of every participant not yet forgotten, in the order they were added.
    ParticipantInfo[] participants() const
    {
        ParticipantInfo[] result;
        result.reserve(order.length);
        foreach (identifier; order)
        {
            result ~= copyInfo(records[identifier]);
        }
        return result;
    }

    /// Number of participants currently in `state`.
    size_t count(ParticipantState state) const
    {
        size_t total;
        foreach (const ref info; records)
        {
            if (info.state == state)
            {
                ++total;
            }
        }
        return total;
    }

    /// Disconnects every remaining participant with reason `shutdown`, emitting their events
    /// while the runtime still exists, then refuses further changes. Called by
    /// `EngineContext.destroy` before domains are destroyed.
    package void destroy()
    {
        if (destroyed)
        {
            return;
        }
        foreach (identifier; order.dup)
        {
            ParticipantInfo* info = identifier in records;
            if (info is null || info.state == ParticipantState.disconnected)
            {
                continue;
            }
            if (info.disconnectReason == ParticipantDisconnectReason.none)
            {
                info.disconnectReason = ParticipantDisconnectReason.shutdown;
            }
            disconnect(*info);
        }
        if (reconnectionHook != 0)
        {
            cast(void) engine.removeRuntimeHook(reconnectionHook);
            reconnectionHook = 0;
        }
        destroyed = true;
    }

    private static ParticipantInfo copyInfo(const ref ParticipantInfo source)
    {
        ParticipantInfo copy;
        copy.id = source.id;
        copy.kind = source.kind;
        copy.state = source.state;
        copy.connection = source.connection;
        copy.displayName = source.displayName;
        copy.disconnectReason = source.disconnectReason;
        copy.principal = source.principal;
        copy.permissions = source.permissions.dup;
        copy.administrative = source.administrative;
        return copy;
    }

    private static string[] copyPermissions(const(string)[] permissions)
    {
        string[] copy;
        foreach (permission; permissions)
        {
            if (permission.length != 0)
            {
                copy ~= permission.idup;
            }
        }
        return copy;
    }

    private bool ready() const
    {
        return !destroyed && engine !is null && !engine.isDestroyed();
    }

    private void insert(ParticipantInfo info)
    {
        records[info.id.value] = info;
        order ~= info.id.value;
    }

    private ParticipantStatus transition(ParticipantId participant, ParticipantState from,
        ParticipantState to, bool remoteOnly)
    {
        if (!ready())
        {
            return ParticipantStatus.contextDestroyed;
        }
        ParticipantInfo* info = participant.value in records;
        if (info is null)
        {
            return ParticipantStatus.notFound;
        }
        if (remoteOnly && info.kind != ParticipantKind.remote)
        {
            return ParticipantStatus.invalidState;
        }
        if (info.state != from)
        {
            return ParticipantStatus.invalidState;
        }
        info.state = to;
        notify(*info, from);
        return ParticipantStatus.success;
    }

    private void disconnect(ref ParticipantInfo info)
    {
        ParticipantState previous = info.state;
        info.state = ParticipantState.disconnected;
        if (info.kind == ParticipantKind.remote)
        {
            connections.remove(info.connection);
        }
        bool awaiting = !destroyed && info.kind == ParticipantKind.remote && !info.administrative &&
            info.principal.length != 0 &&
            (info.disconnectReason == ParticipantDisconnectReason.duplicateLogin ||
                (reconnection.gracePeriodNanoseconds != 0 &&
                    (info.disconnectReason == ParticipantDisconnectReason.transportClosed ||
                        info.disconnectReason == ParticipantDisconnectReason.transportFailed ||
                        info.disconnectReason == ParticipantDisconnectReason.timedOut)));
        if (awaiting)
        {
            if (const(ulong)* earlier = info.principal in awaitingByPrincipal)
            {
                endReconnectionWait(*earlier);
            }
            awaitingByPrincipal[info.principal] = info.id.value;
            reconnectionDeadlines[info.id.value] = reconnectionClock + reconnection.gracePeriodNanoseconds;
        }
        notify(info, previous, awaiting);
    }

    /// The `joined` remote participant acting as `principal`, if any.
    private bool findRemoteByPrincipal(string principal, out ParticipantId participant) const
    {
        foreach_reverse (identifier; order)
        {
            const(ParticipantInfo)* info = identifier in records;
            if (info !is null && info.kind == ParticipantKind.remote &&
                info.state == ParticipantState.joined && info.principal == principal)
            {
                participant = info.id;
                return true;
            }
        }
        return false;
    }

    /// Moves the connection of the authenticating `participant` to the waiting record `previous`.
    private void reclaim(ref ParticipantId participant, ulong previous, const(string)[] permissions)
    {
        ParticipantInfo* temporary = participant.value in records;
        ParticipantConnection connection = temporary.connection;
        string displayName = temporary.displayName;
        ParticipantState temporaryState = temporary.state;
        temporary.connection = ParticipantConnection.init;
        temporary.disconnectReason = ParticipantDisconnectReason.reconnected;
        temporary.state = ParticipantState.disconnected;
        notify(*temporary, temporaryState);
        records.remove(participant.value);
        removeFromOrder(participant.value);

        ParticipantInfo* record = previous in records;
        awaitingByPrincipal.remove(record.principal);
        reconnectionDeadlines.remove(previous);
        record.connection = connection;
        connections[connection] = previous;
        if (displayName.length != 0)
        {
            record.displayName = displayName;
        }
        record.permissions = copyPermissions(permissions);
        record.disconnectReason = ParticipantDisconnectReason.none;
        record.state = ParticipantState.joined;
        participant = record.id;
        notify(*record, ParticipantState.disconnected);
    }

    /// Ends a participant's reconnection grace period with reason `reconnectionExpired`.
    private void endReconnectionWait(ulong identifier)
    {
        reconnectionDeadlines.remove(identifier);
        ParticipantInfo* info = identifier in records;
        if (info is null)
        {
            return;
        }
        if (const(ulong)* waiting = info.principal in awaitingByPrincipal)
        {
            if (*waiting == identifier)
            {
                awaitingByPrincipal.remove(info.principal);
            }
        }
        info.disconnectReason = ParticipantDisconnectReason.reconnectionExpired;
        notify(*info, ParticipantState.disconnected);
    }

    private void removeFromOrder(ulong identifier)
    {
        foreach (index, entry; order)
        {
            if (entry == identifier)
            {
                order = order[0 .. index] ~ order[index + 1 .. $];
                return;
            }
        }
    }

    private void notify(const ref ParticipantInfo info, ParticipantState previous, bool awaiting = false)
    {
        if (engine is null || engine.isDestroyed())
        {
            return;
        }
        ParticipantLifecycleEvent event;
        event.contextIdentifier = engine.id();
        event.participant = info.id.value;
        event.kind = info.kind;
        event.previousState = previous;
        event.currentState = info.state;
        event.reason = info.disconnectReason;
        event.connectionHandle = info.connection.handle;
        event.awaitingReconnection = awaiting;
        size_t length = info.connection.transport.length < event.transport.length - 1 ?
            info.connection.transport.length : event.transport.length - 1;
        event.transport[0 .. length] = info.connection.transport[0 .. length];
        cast(void) engine.emitEvent(&participantLifecycleEventType, &event);
    }
}

extern(C) private sulfur_status advanceReconnectionClock(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* context, void* user)
{
    try
    {
        (cast(ParticipantRegistry) user).advanceReconnectionTime(context is null ? 0 : context.delta_ns);
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception error)
    {
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
}
