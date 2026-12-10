// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.participant_test;

import bluelava.core.authentication;
import bluelava.core.context;
import bluelava.core.participant;
import bluelava.sulfur.native;

private struct RecordedParticipantEvents
{
    ParticipantLifecycleEvent[] events;
}

extern(C) private sulfur_event_flow recordParticipantEvent(const(void)* payload, void* user)
{
    auto recorded = cast(RecordedParticipantEvents*) user;
    recorded.events ~= *cast(const(ParticipantLifecycleEvent)*) payload;
    return SULFUR_EVENT_CONTINUE;
}

private enum transport = "bluelava.network";

/// Test authenticator for scheme `test`: accepts a secret of "ok" as the claimed principal with
/// the configured permissions, answers unavailable for "later" and rejects anything else.
package final class TestAuthenticator : ParticipantAuthenticator
{
    string[] grantedPermissions;
    size_t calls;

    this(string[] permissions = null)
    {
        grantedPermissions = permissions;
    }

    override string authenticatorIdentifier() const
    {
        return "bluelava.test.authenticator";
    }

    override const(string)[] credentialSchemes() const
    {
        static immutable string[] schemes = ["test"];
        return schemes;
    }

    override AuthenticationResult authenticate(const ParticipantInfo participant,
        const ParticipantCredential credential)
    {
        ++calls;
        AuthenticationResult result;
        if (credential.secret == cast(immutable(ubyte)[]) "ok")
        {
            result.outcome = AuthenticationOutcome.accepted;
            result.principal = credential.principal;
            result.permissions = grantedPermissions.dup;
        }
        else if (credential.secret == cast(immutable(ubyte)[]) "later")
        {
            result.outcome = AuthenticationOutcome.unavailable;
        }
        else
        {
            result.diagnostic = "refused";
        }
        return result;
    }
}

package ParticipantCredential testCredential(string principal, string secret = "ok")
{
    return ParticipantCredential("test", principal, cast(immutable(ubyte)[]) secret);
}

// Remote participants pass through connecting, authenticating and joined, and leave through
// disconnecting and disconnected, emitting one event per change.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();

    RecordedParticipantEvents recorded;
    sulfur_event_subscription subscription;
    assert(ctx.registerEvent(&participantLifecycleEventType, 0, &recordParticipantEvent,
        &recorded, &subscription) == SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) ctx.unregisterEvent(subscription);

    ParticipantRegistry registry = ctx.participants();
    assert(registry.registerAuthenticator(new TestAuthenticator(["game.*"])) ==
        ParticipantStatus.success);
    ParticipantId remote;
    assert(registry.addRemote(ParticipantConnection(transport, 7), remote) ==
        ParticipantStatus.success);
    assert(remote.valid());

    ParticipantInfo info;
    assert(registry.find(remote, info));
    assert(info.kind == ParticipantKind.remote);
    assert(info.state == ParticipantState.connecting);
    assert(info.connection.handle == 7);

    // A remote participant cannot skip authentication.
    AuthenticationResult result;
    assert(registry.authenticate(remote, testCredential("alice"), result) ==
        ParticipantStatus.invalidState);
    assert(registry.beginAuthentication(remote) == ParticipantStatus.success);
    assert(!registry.permits(remote, "game.move"));
    assert(registry.authenticate(remote, testCredential("alice"), result) ==
        ParticipantStatus.success);
    assert(registry.find(remote, info));
    assert(info.principal == "alice");
    assert(registry.permits(remote, "game.move"));
    assert(!registry.permits(remote, "admin.kick"));
    assert(registry.setDisplayName(remote, "Remote One") == ParticipantStatus.success);
    assert(registry.count(ParticipantState.joined) == 1);

    assert(registry.beginDisconnect(remote, ParticipantDisconnectReason.requested) ==
        ParticipantStatus.success);
    assert(registry.beginDisconnect(remote, ParticipantDisconnectReason.removed) ==
        ParticipantStatus.invalidState);
    // The reason recorded by beginDisconnect is kept.
    assert(registry.completeDisconnect(remote, ParticipantDisconnectReason.transportClosed) ==
        ParticipantStatus.success);
    assert(registry.find(remote, info));
    assert(info.state == ParticipantState.disconnected);
    assert(info.disconnectReason == ParticipantDisconnectReason.requested);
    assert(info.displayName == "Remote One");
    assert(!registry.permits(remote, "game.move"));

    assert(recorded.events.length == 5);
    immutable ParticipantState[2][5] expected = [
        [ParticipantState.connecting, ParticipantState.connecting],
        [ParticipantState.connecting, ParticipantState.authenticating],
        [ParticipantState.authenticating, ParticipantState.joined],
        [ParticipantState.joined, ParticipantState.disconnecting],
        [ParticipantState.disconnecting, ParticipantState.disconnected],
    ];
    foreach (index, event; recorded.events)
    {
        assert(event.contextIdentifier == ctx.id());
        assert(event.participant == remote.value);
        assert(event.kind == ParticipantKind.remote);
        assert(event.connectionHandle == 7);
        assert(event.transport[0 .. transport.length] == transport);
        assert(event.transport[transport.length] == '\0');
        assert(event.previousState == expected[index][0]);
        assert(event.currentState == expected[index][1]);
    }
    assert(recorded.events[4].reason == ParticipantDisconnectReason.requested);
}

// Connections map to one active participant, are released on disconnect, and identifiers are
// never reused after a record is forgotten.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    ParticipantRegistry registry = ctx.participants();

    ParticipantId invalid;
    assert(registry.addRemote(ParticipantConnection("", 1), invalid) ==
        ParticipantStatus.invalidArgument);
    assert(registry.addRemote(ParticipantConnection(transport, 0), invalid) ==
        ParticipantStatus.invalidArgument);
    assert(!invalid.valid());

    ParticipantId first;
    assert(registry.addRemote(ParticipantConnection(transport, 11), first) ==
        ParticipantStatus.success);
    ParticipantId duplicate;
    assert(registry.addRemote(ParticipantConnection(transport, 11), duplicate) ==
        ParticipantStatus.duplicateConnection);

    // The same handle from a different transport is a different connection.
    ParticipantId otherTransport;
    assert(registry.addRemote(ParticipantConnection("bluelava.network.loopback", 11),
        otherTransport) == ParticipantStatus.success);
    assert(otherTransport.value > first.value);

    ParticipantId found;
    assert(registry.findByConnection(ParticipantConnection(transport, 11), found));
    assert(found == first);

    // A transport can close without warning; completeDisconnect then needs a reason.
    assert(registry.forget(first) == ParticipantStatus.invalidState);
    assert(registry.completeDisconnect(first) == ParticipantStatus.invalidArgument);
    assert(registry.completeDisconnect(first, ParticipantDisconnectReason.transportFailed) ==
        ParticipantStatus.success);
    assert(registry.completeDisconnect(first, ParticipantDisconnectReason.transportFailed) ==
        ParticipantStatus.invalidState);
    assert(!registry.findByConnection(ParticipantConnection(transport, 11), found));
    assert(registry.setDisplayName(first, "late") == ParticipantStatus.invalidState);

    ParticipantId reconnected;
    assert(registry.addRemote(ParticipantConnection(transport, 11), reconnected) ==
        ParticipantStatus.success);
    assert(reconnected != first);

    assert(registry.forget(first) == ParticipantStatus.success);
    ParticipantInfo info;
    assert(!registry.find(first, info));
    assert(registry.forget(first) == ParticipantStatus.notFound);

    ParticipantInfo[] listed = registry.participants();
    assert(listed.length == 2);
    assert(listed[0].id == otherTransport);
    assert(listed[1].id == reconnected);

    ParticipantId next;
    assert(registry.addRemote(ParticipantConnection(transport, 12), next) ==
        ParticipantStatus.success);
    assert(next.value > reconnected.value);
}

// Local participants join immediately and take no part in the remote handshake.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    ParticipantRegistry registry = ctx.participants();

    ParticipantId local;
    assert(registry.addLocal("bad principal", "Player", null, local) ==
        ParticipantStatus.invalidArgument);
    assert(registry.addLocal("local", "Player", ["*"], local) == ParticipantStatus.success);
    ParticipantInfo info;
    assert(registry.find(local, info));
    assert(info.kind == ParticipantKind.local);
    assert(info.state == ParticipantState.joined);
    assert(info.principal == "local");
    assert(info.connection.transport.length == 0);
    assert(registry.permits(local, "anything.at.all"));
    assert(registry.beginAuthentication(local) == ParticipantStatus.invalidState);
    AuthenticationResult result;
    assert(registry.authenticate(local, testCredential("local"), result) ==
        ParticipantStatus.invalidState);
    assert(registry.beginDisconnect(local, ParticipantDisconnectReason.none) ==
        ParticipantStatus.invalidArgument);
    assert(registry.completeDisconnect(local, ParticipantDisconnectReason.requested) ==
        ParticipantStatus.success);

    ParticipantId missing = ParticipantId(local.value + 100);
    assert(registry.beginAuthentication(missing) == ParticipantStatus.notFound);
}

// Destroying the context disconnects every remaining participant with reason shutdown while
// events can still be delivered, then refuses further changes.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);

    RecordedParticipantEvents recorded;
    sulfur_event_subscription subscription;
    assert(ctx.registerEvent(&participantLifecycleEventType, 0, &recordParticipantEvent,
        &recorded, &subscription) == SULFUR_STATUS_SUCCESS);

    ParticipantRegistry registry = ctx.participants();
    ParticipantId local, remote, leaving;
    assert(registry.addLocal("local", "Player", null, local) == ParticipantStatus.success);
    assert(registry.addRemote(ParticipantConnection(transport, 3), remote) ==
        ParticipantStatus.success);
    assert(registry.addRemote(ParticipantConnection(transport, 4), leaving) ==
        ParticipantStatus.success);
    assert(registry.beginDisconnect(leaving, ParticipantDisconnectReason.timedOut) ==
        ParticipantStatus.success);
    recorded.events = null;

    ctx.destroy();

    assert(recorded.events.length == 3);
    foreach (event; recorded.events)
    {
        assert(event.currentState == ParticipantState.disconnected);
    }
    assert(recorded.events[0].participant == local.value);
    assert(recorded.events[0].reason == ParticipantDisconnectReason.shutdown);
    assert(recorded.events[1].participant == remote.value);
    assert(recorded.events[1].reason == ParticipantDisconnectReason.shutdown);
    assert(recorded.events[2].participant == leaving.value);
    assert(recorded.events[2].reason == ParticipantDisconnectReason.timedOut);

    ParticipantInfo info;
    assert(registry.find(remote, info));
    assert(info.state == ParticipantState.disconnected);
    ParticipantId late;
    assert(registry.addLocal("late", "late", null, late) == ParticipantStatus.contextDestroyed);
    assert(registry.forget(remote) == ParticipantStatus.contextDestroyed);
}

// Authentication rejects, defers or refuses unknown schemes, and only one provider may claim a scheme.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    ParticipantRegistry registry = ctx.participants();

    auto authenticator = new TestAuthenticator(["game.*"]);
    assert(registry.registerAuthenticator(null) == ParticipantStatus.invalidArgument);
    assert(registry.registerAuthenticator(authenticator) == ParticipantStatus.success);
    assert(registry.registerAuthenticator(new TestAuthenticator()) ==
        ParticipantStatus.duplicateAuthenticator);

    ParticipantId waiting, refused, unknownScheme;
    assert(registry.addRemote(ParticipantConnection(transport, 1), waiting) == ParticipantStatus.success);
    assert(registry.addRemote(ParticipantConnection(transport, 2), refused) == ParticipantStatus.success);
    assert(registry.addRemote(ParticipantConnection(transport, 3), unknownScheme) ==
        ParticipantStatus.success);
    foreach (participant; [waiting, refused, unknownScheme])
    {
        assert(registry.beginAuthentication(participant) == ParticipantStatus.success);
    }

    AuthenticationResult result;
    assert(registry.authenticate(waiting, testCredential("bob", "later"), result) ==
        ParticipantStatus.authenticationUnavailable);
    ParticipantInfo info;
    assert(registry.find(waiting, info));
    assert(info.state == ParticipantState.authenticating);
    assert(registry.authenticate(waiting, testCredential("bob"), result) == ParticipantStatus.success);

    assert(registry.authenticate(refused, testCredential("eve", "wrong"), result) ==
        ParticipantStatus.authenticationRejected);
    assert(result.diagnostic == "refused");
    assert(registry.find(refused, info));
    assert(info.state == ParticipantState.disconnected);
    assert(info.disconnectReason == ParticipantDisconnectReason.authenticationFailed);
    assert(info.principal.length == 0);

    ParticipantCredential other = ParticipantCredential("password", "carol", cast(immutable(ubyte)[]) "x");
    assert(registry.authenticate(unknownScheme, other, result) ==
        ParticipantStatus.authenticationRejected);
    assert(registry.find(unknownScheme, info));
    assert(info.disconnectReason == ParticipantDisconnectReason.authenticationFailed);

    assert(registry.unregisterAuthenticator(authenticator.authenticatorIdentifier()) ==
        ParticipantStatus.success);
    assert(registry.unregisterAuthenticator(authenticator.authenticatorIdentifier()) ==
        ParticipantStatus.notFound);
    assert(registry.permits(waiting, "game.chat"));
}

// The deployment token authenticator compares SHA-256 digests computed with Sulfur Math.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    ParticipantRegistry registry = ctx.participants();

    immutable(ubyte)[] token = cast(immutable(ubyte)[]) "operator-issued-token";
    sulfur_sha256_digest digest;
    assert(sulfur_sha256_single(token.ptr, token.length, &digest) == SULFUR_STATUS_SUCCESS);
    DeploymentTokenGrant grant;
    grant.principal = "moderator";
    grant.tokenDigest = digest.bytes;
    grant.permissions = ["bluelava.domain.join", "game.moderate"];
    assert(registry.registerAuthenticator(new DeploymentTokenAuthenticator([grant])) ==
        ParticipantStatus.success);

    ParticipantId accepted, refused;
    assert(registry.addRemote(ParticipantConnection(transport, 1), accepted) == ParticipantStatus.success);
    assert(registry.addRemote(ParticipantConnection(transport, 2), refused) == ParticipantStatus.success);
    assert(registry.beginAuthentication(accepted) == ParticipantStatus.success);
    assert(registry.beginAuthentication(refused) == ParticipantStatus.success);

    AuthenticationResult result;
    assert(registry.authenticate(accepted,
        ParticipantCredential(DeploymentTokenAuthenticator.scheme, "moderator", token), result) ==
        ParticipantStatus.success);
    assert(registry.permits(accepted, "game.moderate"));
    assert(!registry.permits(accepted, "game.administer"));

    assert(registry.authenticate(refused, ParticipantCredential(DeploymentTokenAuthenticator.scheme,
        "moderator", cast(immutable(ubyte)[]) "guessed-token"), result) ==
        ParticipantStatus.authenticationRejected);
}

private struct RecordedReconnection
{
    ParticipantLifecycleEvent[] events;
}

extern(C) private sulfur_event_flow recordReconnection(const(void)* payload, void* user)
{
    (cast(RecordedReconnection*) user).events ~= *cast(const(ParticipantLifecycleEvent)*) payload;
    return SULFUR_EVENT_CONTINUE;
}

// A participant whose connection is lost keeps its record, memberships and entities during the
// manifest's grace period and reclaims them by principal; when the period ends they are released
// under the manifest's entity departure policy.
unittest
{
    import bluelava.core.domain : Domain;
    import bluelava.core.entity_control;
    import bluelava.core.entity_control_test : createTestEntity;
    import bluelava.core.entity_model : EntityReference;
    import bluelava.core.manifest;
    import bluelava.core.membership;
    import bluelava.core.membership_test : createTestDomain, joinRemote;
    import bluelava.core.modules : ModuleEngineCompatibility, ModuleExecutionEnvironment, ModuleVersion;

    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    auto ctx = EngineContext.create(config);
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ParticipantRegistry registry = ctx.participants();
    assert(registry.registerAuthenticator(new TestAuthenticator(["bluelava.domain.join.*"])) ==
        ParticipantStatus.success);

    GameManifest manifest;
    manifest.identifier = "bluelava.test.reconnection";
    manifest.title = "Reconnection";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
    manifest.multiplayer.reconnectionGraceNanoseconds = 1_000;
    manifest.multiplayer.entityDeparture = EntityDeparturePolicy.destroy;
    GameManifest invalid = manifest;
    invalid.multiplayer.duplicateLogin = cast(DuplicateLoginPolicy) 9;
    assert(validateGameManifest(invalid) == ManifestStatus.invalidMultiplayerConfig);

    // Remote play settings: a listen server needs remote authority, and replicated domains must be
    // valid, unique and not menu domains. Without an explicit list, the session's gameplay domains
    // are replicated.
    invalid = manifest;
    invalid.multiplayer.allowListenServer = true;
    assert(validateGameManifest(invalid) == ManifestStatus.invalidMultiplayerConfig);
    invalid.multiplayer.allowRemoteAuthority = true;
    assert(validateGameManifest(invalid) == ManifestStatus.success);
    invalid.multiplayer.replicatedDomains = ["arena", "arena"];
    assert(validateGameManifest(invalid) == ManifestStatus.invalidMultiplayerConfig);
    invalid.multiplayer.replicatedDomains = ["arena"];
    assert(validateGameManifest(invalid) == ManifestStatus.success);
    assert(effectiveReplicatedDomains(invalid) == ["arena"]);
    invalid.multiplayer.replicatedDomains = null;
    invalid.session.gameplayDomains = ["world"];
    assert(effectiveReplicatedDomains(invalid) == ["world"]);
    invalid = manifest;
    invalid.commandBindings = [CommandInputBinding("jump", "arena", "game.jump")];
    assert(validateGameManifest(invalid) == ManifestStatus.success);
    invalid.commandBindings[0].trigger = cast(CommandBindingTrigger) 7;
    assert(validateGameManifest(invalid) == ManifestStatus.invalidCommandBinding);
    invalid.commandBindings = [CommandInputBinding("jump", "arena", "bad command")];
    assert(validateGameManifest(invalid) == ManifestStatus.invalidCommandBinding);

    assert(ctx.applyManifest(manifest) == ManifestStatus.success);
    assert(registry.reconnectionPolicy().gracePeriodNanoseconds == 1_000);
    assert(ctx.entityControl().departurePolicy() == EntityDeparturePolicy.destroy);

    RecordedReconnection recorded;
    sulfur_event_subscription subscription;
    assert(ctx.registerEvent(&participantLifecycleEventType, 0, &recordReconnection, &recorded,
        &subscription) == SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) ctx.unregisterEvent(subscription);

    Domain arena = createTestDomain(ctx, "arena");
    EntityReference avatar = createTestEntity(arena, 1);
    ParticipantId alice = joinRemote(ctx, 1, "alice");
    assert(ctx.membership().admit(alice, "arena") == MembershipStatus.success);
    assert(ctx.entityControl().assignOwner(avatar, alice) == EntityControlStatus.success);

    // Lost connection: the record waits; a requested leave would not.
    assert(registry.completeDisconnect(alice, ParticipantDisconnectReason.transportFailed) ==
        ParticipantStatus.success);
    assert(recorded.events[$ - 1].awaitingReconnection);
    assert(registry.awaitingReconnection(alice));
    assert(ctx.membership().isMember(alice, "arena"));
    registry.advanceReconnectionTime(999);
    assert(registry.awaitingReconnection(alice));

    // Reconnecting as the same principal reclaims the record on the new connection.
    ParticipantId reconnected = joinRemote(ctx, 2, "alice");
    assert(reconnected == alice);
    ParticipantInfo info;
    assert(registry.find(alice, info) && info.state == ParticipantState.joined);
    assert(info.connection.handle == 2 && info.disconnectReason == ParticipantDisconnectReason.none);
    ParticipantId byConnection;
    assert(registry.findByConnection(ParticipantConnection("bluelava.network", 2), byConnection) &&
        byConnection == alice);
    assert(ctx.membership().isMember(alice, "arena"));
    assert(ctx.entityControl().owner(avatar) == alice);
    assert(!registry.awaitingReconnection(alice));
    assert(registry.participants().length == 1);
    assert(recorded.events[$ - 2].reason == ParticipantDisconnectReason.reconnected);
    assert(recorded.events[$ - 2].connectionHandle == 0);
    assert(recorded.events[$ - 1].previousState == ParticipantState.disconnected &&
        recorded.events[$ - 1].currentState == ParticipantState.joined);

    // When the grace period ends, membership ends and the departure policy destroys the entity.
    assert(registry.completeDisconnect(alice, ParticipantDisconnectReason.transportClosed) ==
        ParticipantStatus.success);
    registry.advanceReconnectionTime(1_000);
    assert(!registry.awaitingReconnection(alice));
    assert(registry.find(alice, info) && info.disconnectReason == ParticipantDisconnectReason.reconnectionExpired);
    assert(!recorded.events[$ - 1].awaitingReconnection);
    assert(!ctx.membership().isMember(alice, "arena"));
    assert(!ctx.entityControl().find(avatar, *new EntityControlInfo));
    import bluelava.core.entity_model : Entity, EntityStatus;
    Entity gone;
    assert(arena.entities().resolve(avatar, gone) != EntityStatus.success);
    ParticipantId fresh = joinRemote(ctx, 3, "alice");
    assert(fresh != alice);

    // Leaving on request does not wait, and forgetting a waiting record ends its wait.
    assert(registry.completeDisconnect(fresh, ParticipantDisconnectReason.requested) ==
        ParticipantStatus.success);
    assert(!registry.awaitingReconnection(fresh));
    ParticipantId bob = joinRemote(ctx, 4, "bob");
    assert(registry.completeDisconnect(bob, ParticipantDisconnectReason.timedOut) == ParticipantStatus.success);
    assert(registry.awaitingReconnection(bob));
    assert(registry.forget(bob) == ParticipantStatus.success);
    assert(recorded.events[$ - 1].reason == ParticipantDisconnectReason.reconnectionExpired);
    assert(joinRemote(ctx, 5, "bob") != bob);
}

// Duplicate logins of a principal replace the earlier connection, are refused, or are allowed.
unittest
{
    import bluelava.core.membership;
    import bluelava.core.membership_test : createTestDomain, joinRemote;

    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    ParticipantRegistry registry = ctx.participants();
    assert(registry.registerAuthenticator(new TestAuthenticator(["bluelava.domain.join.*"])) ==
        ParticipantStatus.success);
    cast(void) createTestDomain(ctx, "arena");
    assert(registry.reconnectionPolicy().duplicateLogin == DuplicateLoginPolicy.replaceExisting);

    RecordedReconnection recorded;
    sulfur_event_subscription subscription;
    assert(ctx.registerEvent(&participantLifecycleEventType, 0, &recordReconnection, &recorded,
        &subscription) == SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) ctx.unregisterEvent(subscription);

    // Replace: the earlier connection is dropped and the new one takes over its record.
    ParticipantId alice = joinRemote(ctx, 1, "alice");
    assert(ctx.membership().admit(alice, "arena") == MembershipStatus.success);
    recorded.events = null;
    assert(joinRemote(ctx, 2, "alice") == alice);
    bool droppedEarlier;
    foreach (event; recorded.events)
    {
        if (event.participant == alice.value && event.connectionHandle == 1 &&
            event.currentState == ParticipantState.disconnected)
        {
            droppedEarlier = event.reason == ParticipantDisconnectReason.duplicateLogin &&
                event.awaitingReconnection;
        }
    }
    assert(droppedEarlier);
    ParticipantInfo info;
    assert(registry.find(alice, info) && info.state == ParticipantState.joined && info.connection.handle == 2);
    assert(ctx.membership().isMember(alice, "arena"));
    ParticipantId unused;
    assert(!registry.findByConnection(ParticipantConnection("bluelava.network", 1), unused));

    // Reject: the new connection is refused.
    registry.setReconnectionPolicy(ParticipantReconnectionPolicy(0, DuplicateLoginPolicy.rejectNew));
    ParticipantId second;
    assert(registry.addRemote(ParticipantConnection("bluelava.network", 3), second) == ParticipantStatus.success);
    assert(registry.beginAuthentication(second) == ParticipantStatus.success);
    AuthenticationResult result;
    assert(registry.authenticate(second, testCredential("alice"), result) == ParticipantStatus.duplicateLogin);
    assert(registry.find(second, info) && info.state == ParticipantState.disconnected);
    assert(info.disconnectReason == ParticipantDisconnectReason.duplicateLogin);
    assert(registry.find(alice, info) && info.state == ParticipantState.joined);

    // Allow: both join separately.
    registry.setReconnectionPolicy(ParticipantReconnectionPolicy(0, DuplicateLoginPolicy.allow));
    ParticipantId third = joinRemote(ctx, 4, "alice");
    assert(third != alice);
    assert(registry.find(alice, info) && info.state == ParticipantState.joined);
    assert(registry.count(ParticipantState.joined) == 2);
}
