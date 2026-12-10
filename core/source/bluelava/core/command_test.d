// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.command_test;

import bluelava.core.command;
import bluelava.core.context;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types;
import bluelava.core.entity_control;
import bluelava.core.entity_control_test : createTestEntity;
import bluelava.core.entity_model;
import bluelava.core.membership;
import bluelava.core.membership_test : createTestDomain, joinRemote;
import bluelava.core.participant;
import bluelava.core.participant_test : TestAuthenticator;
import bluelava.core.persistence_model;
import bluelava.core.types;
import bluelava.sulfur.native;

private @CommandPayload("test.move")
struct MovePayload
{
    @Editable double dx = 0;
    @Editable @Minimum(-10) @Maximum(10) double dy = 0;
}

private struct RecordedResults
{
    CommandResultEvent[] events;
}

extern(C) private sulfur_event_flow recordResult(const(void)* payload, void* user)
{
    (cast(RecordedResults*) user).events ~= *cast(const(CommandResultEvent)*) payload;
    return SULFUR_EVENT_CONTINUE;
}

private PropertyValue move(double dx, double dy)
{
    return propMap([PropertyMapEntry("dx", propFloat(dx)), PropertyMapEntry("dy", propFloat(dy))]);
}

private EngineContext commandContext(out Domain arena)
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    auto ctx = EngineContext.create(config);
    assert(ctx !is null);
    assert(ctx.participants().registerAuthenticator(
        new TestAuthenticator(["bluelava.domain.join.*", "game.move"])) == ParticipantStatus.success);
    assert(ctx.types().register!MovePayload("test.mod") == TypeRegistrationStatus.success);
    arena = createTestDomain(ctx, "arena");
    assert(arena.start() == DomainStatus.success);
    return ctx;
}

// Submissions are validated against membership, permission, target control and the payload
// schema, then applied in submission order with the payload decoded into the registered type.
unittest
{
    Domain arena;
    auto ctx = commandContext(arena);
    scope (exit) ctx.destroy();
    RecordedResults recorded;
    sulfur_event_subscription subscription;
    assert(ctx.registerEvent(&commandResultEventType, 0, &recordResult, &recorded, &subscription) ==
        SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) ctx.unregisterEvent(subscription);

    EntityReference avatar = createTestEntity(arena, 1);
    EntityReference other = createTestEntity(arena, 2);
    double[] applied;
    CommandProcessor commands = ctx.commands();
    assert(commands.register(CommandDescriptor("test.move", "test.move", "game.move",
        CommandTarget.controlledEntity), (ref CommandExecution execution) {
            auto payload = cast(const(MovePayload)*) execution.payload;
            if (payload.dx < 0)
            {
                return CommandResult(CommandStatus.rejected, "cannot move backwards");
            }
            applied ~= payload.dx;
            assert(execution.target == avatar);
            return CommandResult(CommandStatus.applied);
        }) == CommandStatus.success);
    assert(commands.register(CommandDescriptor("test.move", null), (ref CommandExecution) =>
        CommandResult()) == CommandStatus.duplicateCommand);
    assert(commands.register(CommandDescriptor("test.bad", "test.unregistered"), (ref CommandExecution) =>
        CommandResult()) == CommandStatus.invalidPayload);

    ParticipantId alice = joinRemote(ctx, 1, "alice");
    ulong ticket;
    string diagnostic;
    assert(commands.submit(alice, "arena", "test.move", avatar, move(1, 0), 1, ticket, diagnostic) ==
        CommandStatus.notMember);
    assert(ctx.membership().admit(alice, "arena") == MembershipStatus.success);
    assert(commands.submit(alice, "arena", "test.move", avatar, move(1, 0), 1, ticket, diagnostic) ==
        CommandStatus.notControlled);
    assert(ctx.entityControl().assignOwner(avatar, alice) == EntityControlStatus.success);
    assert(commands.submit(alice, "arena", "test.unknown", avatar, move(1, 0), 1, ticket, diagnostic) ==
        CommandStatus.unknownCommand);
    assert(commands.submit(alice, "arena", "test.move", other, move(1, 0), 1, ticket, diagnostic) ==
        CommandStatus.notControlled);
    assert(commands.submit(alice, "arena", "test.move", avatar, move(1, 50), 1, ticket, diagnostic) ==
        CommandStatus.invalidPayload);
    assert(commands.submit(alice, "arena", "test.move", avatar,
        propMap([PropertyMapEntry("dz", propFloat(1))]), 1, ticket, diagnostic) == CommandStatus.invalidPayload);
    assert(commands.submit(alice, "arena", "test.move", avatar,
        propMap([PropertyMapEntry("dx", propInt(1))]), 1, ticket, diagnostic) == CommandStatus.invalidPayload);

    ulong first, second, third;
    assert(commands.submit(alice, "arena", "test.move", avatar, move(1, 0), 10, first, diagnostic) ==
        CommandStatus.queued);
    assert(commands.submit(alice, "arena", "test.move", avatar, move(-1, 0), 11, second, diagnostic) ==
        CommandStatus.queued);
    assert(commands.submit(alice, "arena", "test.move", avatar, move(3, 0), 12, third, diagnostic) ==
        CommandStatus.queued);
    assert(applied.length == 0 && commands.pendingCount() == 3);

    commands.applyQueued();
    assert(applied == [1.0, 3.0]);
    CommandOutcome outcome;
    assert(commands.outcome(first, outcome) && outcome.status == CommandStatus.applied);
    assert(commands.outcome(second, outcome) && outcome.status == CommandStatus.rejected);
    assert(outcome.diagnostic == "cannot move backwards" && outcome.clientSequence == 11);
    assert(recorded.events.length == 3);
    assert(recorded.events[2].ticket == third && recorded.events[2].clientSequence == 12);
}

// Commands are validated again when applied, wait while their domain is paused, are applied by
// the runtime hook, and local participants use the same path.
unittest
{
    Domain arena;
    auto ctx = commandContext(arena);
    scope (exit) ctx.destroy();
    EntityReference avatar = createTestEntity(arena, 1);
    size_t appliedCount;
    CommandProcessor commands = ctx.commands();
    assert(commands.register(CommandDescriptor("test.move", "test.move", null,
        CommandTarget.ownedEntity), (ref CommandExecution) {
            ++appliedCount;
            return CommandResult(CommandStatus.applied);
        }) == CommandStatus.success);
    assert(commands.register(CommandDescriptor("test.wave"), (ref CommandExecution) {
            ++appliedCount;
            return CommandResult(CommandStatus.applied);
        }) == CommandStatus.success);

    ParticipantId alice = joinRemote(ctx, 1, "alice");
    assert(ctx.membership().admit(alice, "arena") == MembershipStatus.success);
    assert(ctx.entityControl().assignOwner(avatar, alice) == EntityControlStatus.success);
    ulong revoked;
    string diagnostic;
    assert(commands.submit(alice, "arena", "test.move", avatar, move(1, 0), 1, revoked, diagnostic) ==
        CommandStatus.queued);
    assert(ctx.entityControl().assignOwner(avatar, ParticipantId.init) == EntityControlStatus.success);
    commands.applyQueued();
    CommandOutcome outcome;
    assert(commands.outcome(revoked, outcome) && outcome.status == CommandStatus.notControlled);
    assert(appliedCount == 0);

    ParticipantId host;
    assert(ctx.participants().addLocal("host", "Host", ["bluelava.domain.join.arena"], host) ==
        ParticipantStatus.success);
    assert(ctx.membership().admit(host, "arena") == MembershipStatus.success);
    ulong local;
    assert(commands.submit(host, "arena", "test.wave", EntityReference.init, propMap(null), 2, local,
        diagnostic) == CommandStatus.queued);
    ulong refused;
    assert(commands.submit(host, "arena", "test.wave", EntityReference.init, move(1, 1), 2, refused,
        diagnostic) == CommandStatus.invalidPayload);

    assert(arena.pause() == DomainStatus.success);
    commands.applyQueued();
    assert(commands.pendingCount() == 1 && appliedCount == 0);
    assert(arena.resume() == DomainStatus.success);

    assert(ctx.initialize() == SULFUR_STATUS_SUCCESS);
    assert(ctx.tick() == SULFUR_STATUS_SUCCESS);
    assert(commands.pendingCount() == 0 && appliedCount == 1);
    assert(commands.outcome(local, outcome) && outcome.status == CommandStatus.applied);

    commands.setQueueLimit(1);
    ulong queued;
    assert(commands.submit(host, "arena", "test.wave", EntityReference.init, propMap(null), 3, queued,
        diagnostic) == CommandStatus.queued);
    assert(commands.submit(host, "arena", "test.wave", EntityReference.init, propMap(null), 4, queued,
        diagnostic) == CommandStatus.queueFull);
}
