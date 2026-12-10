// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.commands_test;

import bluelava.core.command;
import bluelava.core.context;
import bluelava.core.domain : Domain, DomainConfig;
import bluelava.core.entity_control;
import bluelava.core.entity_model;
import bluelava.core.manifest : CommandBindingTarget, CommandBindingTrigger, CommandInputBinding;
import bluelava.core.membership;
import bluelava.core.participant;
import bluelava.core.persistence_model;
import bluelava.core.types;
import bluelava.modules.input.api : InputActionPhase, InputActionValueKind;
import bluelava.modules.input.commands;
import bluelava.modules.input.events : InputActionEventPayload, inputActionEventType;
import bluelava.sulfur.native;

private @CommandPayload("test.throttle")
struct ThrottlePayload
{
    @Editable double amount = 0;
}

private void act(EngineContext ctx, string action, InputActionValueKind kind, bool pressed, bool released,
    double scalar = 0, InputActionPhase phase = InputActionPhase.pressed)
{
    InputActionEventPayload event;
    event.contextIdentifier = ctx.id();
    event.actionBuffer[0 .. action.length] = action[];
    event.actionLength = action.length;
    event.valueKind = kind;
    event.phase = phase;
    event.pressed = pressed;
    event.released = released;
    event.active = pressed;
    event.scalar = scalar;
    assert(ctx.emitEvent(&inputActionEventType, &event) == SULFUR_STATUS_SUCCESS);
}

/// Records submissions the way a remote route would receive them.
private final class RecordingRoute : CommandRoute
{
    string[] commands;
    EntityReference[] targets;
    EntityReference controlled;

    CommandStatus submitCommand(string domainIdentifier, string command, EntityReference target,
        const PropertyValue payload, out string diagnostic)
    {
        commands ~= command;
        targets ~= target;
        return CommandStatus.queued;
    }

    EntityReference[] controlledEntities(string domainIdentifier)
    {
        return controlled == EntityReference.init ? null : [controlled];
    }
}

// The manifest's command bindings turn input actions into commands through the local participant's
// route, with the controlled entity as target and the action value as payload; the same bindings
// drive any other route unchanged.
unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    auto ctx = EngineContext.create(config);
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.types().register!ThrottlePayload("test.mod") == TypeRegistrationStatus.success);
    DomainConfig domainConfig;
    domainConfig.identifier = "arena";
    domainConfig.name = "Arena";
    domainConfig.description = "input command test";
    Domain arena;
    assert(ctx.domains().create(domainConfig, arena) == DomainStatus.success);
    assert(arena.start() == DomainStatus.success);
    Entity car;
    assert(arena.entities().create(EntityConfig(1, "car"), car) == EntityStatus.success);

    double[] throttles;
    size_t horns;
    assert(ctx.commands().register(CommandDescriptor("test.throttle", "test.throttle", null,
        CommandTarget.controlledEntity), (ref CommandExecution execution) {
            assert(execution.target == car.reference());
            throttles ~= (cast(const(ThrottlePayload)*) execution.payload).amount;
            return CommandResult(CommandStatus.applied);
        }) == CommandStatus.success);
    assert(ctx.commands().register(CommandDescriptor("test.horn", null), (ref CommandExecution) {
        ++horns;
        return CommandResult(CommandStatus.applied);
    }) == CommandStatus.success);

    ParticipantId local;
    assert(ctx.participants().addLocal("local", "Local", ["*"], local) == ParticipantStatus.success);
    assert(ctx.membership().admit(local, "arena") == MembershipStatus.success);

    auto bindings = [
        CommandInputBinding("drive", "arena", "test.throttle", CommandBindingTrigger.changed,
            CommandBindingTarget.controlledEntity, "amount"),
        CommandInputBinding("horn", "arena", "test.horn", CommandBindingTrigger.released),
    ];
    auto bridge = new InputCommandBridge(ctx, bindings, new LocalCommandRoute(ctx, local));
    assert(bridge.open() == SULFUR_STATUS_SUCCESS);
    scope (exit) bridge.close();

    // Without a controlled entity there is no target, so nothing is submitted.
    act(ctx, "drive", InputActionValueKind.scalar, true, false, 0.5);
    assert(bridge.statistics().withoutTarget == 1);
    assert(ctx.entityControl().assignOwner(car.reference(), local) == EntityControlStatus.success);

    act(ctx, "drive", InputActionValueKind.scalar, true, false, 0.5);
    act(ctx, "drive", InputActionValueKind.scalar, false, false, 0.75, InputActionPhase.changed);
    act(ctx, "horn", InputActionValueKind.digital, true, false);
    act(ctx, "horn", InputActionValueKind.digital, false, true, 0, InputActionPhase.released);
    act(ctx, "unbound", InputActionValueKind.digital, true, false);
    assert(bridge.statistics().submitted == 3 && bridge.statistics().refused == 0);
    ctx.commands().applyQueued();
    assert(throttles == [0.5, 0.75] && horns == 1);

    // The same bindings submit through another route, such as a remote authority's.
    auto remote = new RecordingRoute();
    remote.controlled = car.reference();
    bridge.setRoute(remote);
    act(ctx, "drive", InputActionValueKind.scalar, true, false, 1);
    act(ctx, "horn", InputActionValueKind.digital, false, true, 0, InputActionPhase.released);
    assert(remote.commands == ["test.throttle", "test.horn"]);
    assert(remote.targets == [car.reference(), EntityReference.init]);
    ctx.commands().applyQueued();
    assert(throttles.length == 2 && horns == 1);
}
